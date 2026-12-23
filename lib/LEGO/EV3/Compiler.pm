package LEGO::EV3::Compiler;

# Compiles a Program IR (mindstorms-basic/docs/ir.md) into an EV3 program
# (.rbf). This is the reference for the JavaScript compiler in the IDE,
# which must produce the same bytes for the same program.
#
#   my $rbf = LEGO::EV3::Compiler->compile_json($json)->image;
#
# All values are floats. A number constant passed to a float parameter is
# read as raw float bits by the firmware, so it is encoded as the 4-byte
# IEEE 754 pattern. Integer parameters (speeds, times, ports) get integer
# constants, or a float converted with MOVEF_8/16/32 (which truncates).

use strict; use warnings;

use B ();
use Carp qw(croak);
use JSON::PP ();
use LEGO::EV3::Program;
use LEGO::EV3::Command qw(LC LC0 LC2 LC4 LCS);

use constant {
    opPROGRAM_STOP => 0x02,
    opADD16 => 0x11, opADDF => 0x13, opSUBF => 0x17, opMUL16 => 0x19, opMULF => 0x1B, opDIVF => 0x1F,
    opMOVE8_F => 0x33, opMOVE16_F => 0x37, opMOVE32_F => 0x3B,
    opMOVEF_8 => 0x3C, opMOVEF_16 => 0x3D, opMOVEF_32 => 0x3E, opMOVEF_F => 0x3F,
    opJR => 0x40,
    opSTRINGS => 0x7D, opUI_WRITE => 0x82, opUI_BUTTON => 0x83, opUI_DRAW => 0x84,
    opTIMER_WAIT => 0x85, opTIMER_READY => 0x86, opTIMER_READ => 0x87,
    opMATH => 0x8D, opRANDOM => 0x8E,
    opSOUND => 0x94, opSOUND_READY => 0x96, opINPUT_DEVICE => 0x99,
    opOUTPUT_STOP => 0xA3, opOUTPUT_SPEED => 0xA5, opOUTPUT_START => 0xA6, opOUTPUT_READY => 0xAA,
    opOUTPUT_STEP_SPEED => 0xAE, opOUTPUT_TIME_SPEED => 0xAF,
    opOUTPUT_STEP_SYNC => 0xB0, opOUTPUT_TIME_SYNC => 0xB1, opOUTPUT_GET_COUNT => 0xB3,
    opMAILBOX_OPEN => 0xD8, opMAILBOX_READ => 0xDA, opMAILBOX_READY => 0xDC,
};

use constant {
    MATH_ABS => 6, MATH_MOD => 2, MATH_NEGATE => 7,
    STRING_GET_SIZE => 1, STRING_ADD => 2, STRING_DUPLICATE => 5, STRING_VALUE_FORMATTED => 11,
    DATA_F => 3,
    DRAW_UPDATE => 0, DRAW_TEXT => 5, DRAW_TOPLINE => 18, DRAW_FILLWINDOW => 19,
    BUTTON_SHORTPRESS => 1, BUTTON_FLUSH => 4, BUTTON_PRESSED => 9,
    SOUND_TONE => 1, SOUND_PLAY => 2, LED => 27, READY_SI => 29,
    CURRENT_SLOT => -1,
};

use constant {
    VOLUME      => 30,      # percent, for beeps and sounds
    LINE_HEIGHT => 16,      # pixels per text line, normal font
    CHAR_WIDTH  => 8,
    NUMBER_SIZE => 16,      # bytes for a number printed as text
    GOSUB_DEPTH => 8,
    SEND_SLOT   => 44,      # bytes per SEND box: count, kind, number, text
    SEND_TEXT   => 32,      # text bytes in a slot, with the closing 0
    MAX_BOXES   => 8,       # different boxes for SEND, and for RECEIVE
    SCREEN_LINES => 8,      # text lines on the screen (and in its mirror)
};

# compare opcodes on floats: (set a flag, jump)
my %COMPARE = ('<' => [0x47, 0x67], '>' => [0x4B, 0x6B], '=' => [0x4F, 0x6F],
               '<>' => [0x53, 0x73], '<=' => [0x57, 0x77], '>=' => [0x5B, 0x7B]);
my %NEGATE = ('<' => '>=', '>' => '<=', '=' => '<>', '<>' => '=', '<=' => '>', '>=' => '<');
my %ARITH = ('+' => opADDF, '-' => opSUBF, '*' => opMULF, '/' => opDIVF);
my %BUTTON = (up => 1, center => 2, down => 3, right => 4, left => 5, back => 6);
my %LIGHT = (off => 0, green => 1, red => 2, orange => 3);
my %LIGHT_MODE = (steady => 0, flash => 3, pulse => 6);
# sensor: READY_SI mode (type 0 leaves the sensor type as it is)
my @SOUNDS = qw(Click Startup PowerDown OverpowerAlert GeneralAlarm DownloadSucces);
my %SENSOR_MODE = (touch => 0, distance => 0, color => 2, reflect => 0, gyro => 0);

sub compile_json {
    my ($class, $json) = @_;
    return $class->compile(JSON::PP->new->decode($json));
}

sub compile {
    my ($class, $ir) = @_;
    croak "Not a version 1 program" unless ref $ir eq 'HASH' and ($ir->{version} // 0) == 1;
    my $p = LEGO::EV3::Program->new;
    my $self = bless {ir => $ir, program => $p, procs => {}}, $class;

    # one subroutine object per procedure, created in name order
    my $procs = $ir->{procedures} // {};
    $self->{procs}{$_} = $p->subroutine for sort keys %$procs;

    # Mailboxes. SEND: one slot per box at the start of the globals, in
    # box name order, that the computer reads with MEMORY_READ (the brick
    # can't send a mailbox message to a computer on USB):
    #   count (float, +1 per message), kind (1 number, 2 text), number, text
    # RECEIVE: a real mailbox per box, opened here, numbered in name order.
    for my $box (_boxes($ir, 'send')) {
        $self->{send}{$box} = {map { $_ => $p->global($_ eq 'text' ? SEND_TEXT : 4) } qw(count kind number text)};
    }
    # the screen mirror, right after the SEND slots (screen_mirror)
    if (my $mirror = $class->screen_mirror($ir)) {
        $self->{screen} = {count => $p->global(4), width => $mirror->{width},
            lines => [map { $p->global($mirror->{width}) } 1 .. SCREEN_LINES]};
    }
    my @receive = _boxes($ir, 'receive');
    for my $i (0 .. $#receive) {
        $self->{receive}{$receive[$i]} = $i;
        $p->op(opMAILBOX_OPEN, $i, LCS(_text($receive[$i])), DATA_F, 0, 0);
    }

    # the timer counts from the start of the program
    $self->{start} = $p->var('_start') if _uses($ir, sub { ($_[0]{sensor} // '') eq 'timer' });
    if ($self->{start}) {
        my $t = $p->temp(4);
        $p->op(opTIMER_READ, $t)->op(opMOVE32_F, $t, $self->{start});
    }
    # programs that print get the whole screen, and a line cursor
    if (_uses($ir, sub { ($_[0]{type} // '') =~ /^(print|clear)$/ })) {
        $self->{cursor} = $p->var('_line');
        $self->_clear($p);
    }

    $self->{motors} = _uses($ir, sub { ($_[0]{type} // '') =~ /^(motor|steer)$/ });

    # procedure names start with a letter, so "_" can't clash with one
    $self->_object($p, $ir->{body}, '_');
    $self->_stop_all($p);
    for my $name (sort keys %$procs) {
        $self->_object($self->{procs}{$name}, $procs->{$name}, $name);
    }
    return $p;
}

# does any node in the program satisfy the test?
sub _uses {
    my ($node, $test) = @_;
    if (ref $node eq 'ARRAY') { _uses($_, $test) and return 1 for @$node }
    elsif (ref $node eq 'HASH') {
        return 1 if $test->($node);
        _uses($node->{$_}, $test) and return 1 for sort keys %$node;
    }
    return 0;
}

# ---- objects and statements --------------------------------------------------

sub _object {
    my ($self, $o, $body, $scope) = @_;
    local $self->{o} = $o;
    local $self->{pool} = {};
    local $self->{gosub} = [];            # return labels, one per gosub
    local $self->{scope} = $scope;
    local $self->{returns} = 0;
    $self->_body($body);

    # the return dispatch goes after the object's code; with nothing to
    # return to, a return ends the procedure (or the program in main)
    if (@{$self->{gosub}}) { $self->_jump_end }
    elsif ($self->{returns}) { $o->label("_return_$scope") }
}

sub _body {
    my ($self, $body) = @_;
    $self->_statement($_) for @$body;
}

sub _o { $_[0]{o} }

# temporaries are reused from one statement to the next
sub _temp {
    my ($self, $size) = @_;
    my $pool = $self->{pool};
    my $list = $pool->{list}{$size} //= [];
    my $n = $pool->{used}{$size}++ // 0;
    push @$list, $self->_o->temp($size) if $n >= @$list;
    return $list->[$n];
}

# a temporary that lives as long as the program (loop counters)
sub _keep { my ($self, $size) = @_; return $self->_o->temp($size) }

sub _label { my ($self, $hint) = @_; return $self->_o->new_label($hint) }
sub _user_label { my ($self, $name) = @_; return "u_$name" }

sub _statement {
    my ($self, $s) = @_;
    $self->{pool}{used} = {};
    my $o = $self->_o;
    my $t = $s->{type};
    my $m = "_s_$t";
    croak "The compiler can't do \"$t\" yet" unless $self->can($m);
    $self->$m($s, $o);
}

sub _s_comment {}

sub _s_label { my ($self, $s, $o) = @_; $o->label($self->_user_label($s->{name})) }

sub _s_goto { my ($self, $s, $o) = @_; $o->jump($self->_user_label($s->{label})) }

sub _s_end {
    my ($self, $s, $o) = @_;
    $self->_stop_all($o);
    $o->op(opPROGRAM_STOP, CURRENT_SLOT);
}

sub _s_call {
    my ($self, $s, $o) = @_;
    my $sub = $self->{procs}{$s->{name}} // croak "No procedure $s->{name}";
    $o->call($sub);
}

sub _s_set {
    my ($self, $s, $o) = @_;
    $o->op(opMOVEF_F, $self->_expr($s->{value}), $o->var($s->{var}));
}

sub _s_if {
    my ($self, $s, $o) = @_;
    my $else = $self->_label('else');
    $self->_jump_unless($s->{cond}, $else);
    $self->_body($s->{then});
    if ($s->{else}) {
        my $end = $self->_label('fi');
        $o->jump($end);
        $o->label($else);
        $self->_body($s->{else});
        $o->label($end);
    } else {
        $o->label($else);
    }
}

sub _s_while {
    my ($self, $s, $o) = @_;
    my ($top, $end) = ($self->_label('while'), $self->_label('wend'));
    $o->label($top);
    $self->_jump_unless($s->{cond}, $end);
    $self->_body($s->{body});
    $o->jump($top);
    $o->label($end);
}

sub _s_forever {
    my ($self, $s, $o) = @_;
    my $top = $self->_label('do');
    $o->label($top);
    $self->_body($s->{body});
    $o->jump($top);
}

sub _s_repeat {
    my ($self, $s, $o) = @_;
    my $count = $self->_keep(4);
    $o->op(opMOVEF_F, $self->_expr($s->{times}), $count);
    my ($top, $end) = ($self->_label('rep'), $self->_label('erep'));
    $o->label($top);
    $o->_jump($COMPARE{'<='}[1], $end, $count, F(0.5));
    $self->_body($s->{body});
    $o->op(opSUBF, $count, F(1), $count);
    $o->jump($top);
    $o->label($end);
}

sub _s_for {
    my ($self, $s, $o) = @_;
    my $var = $o->var($s->{var});
    $o->op(opMOVEF_F, $self->_expr($s->{from}), $var);
    my $limit = $self->_keep(4);
    $o->op(opMOVEF_F, $self->_expr($s->{to}), $limit);
    my $step = F(1);
    my $step_known = 1;
    if (exists $s->{step}) {
        if (_is_number($s->{step})) { $step = F($s->{step}); $step_known = $s->{step} >= 0 ? 1 : -1 }
        else { $step = $self->_keep(4); $o->op(opMOVEF_F, $self->_expr($s->{step}), $step); $step_known = 0 }
    }
    my ($top, $end) = ($self->_label('for'), $self->_label('next'));
    $o->label($top);
    if ($step_known > 0) { $o->_jump($COMPARE{'>'}[1], $end, $var, $limit) }
    elsif ($step_known < 0) { $o->_jump($COMPARE{'<'}[1], $end, $var, $limit) }
    else {
        # the direction is only known when the program runs
        my ($down, $body) = ($self->_label('down'), $self->_label('body'));
        $o->_jump($COMPARE{'<'}[1], $down, $step, F(0));
        $o->_jump($COMPARE{'>'}[1], $end, $var, $limit);
        $o->jump($body);
        $o->label($down);
        $o->_jump($COMPARE{'<'}[1], $end, $var, $limit);
        $o->label($body);
    }
    $self->_body($s->{body});
    $o->op(opADDF, $var, $step, $var);
    $o->jump($top);
    $o->label($end);
}

# ---- gosub and return --------------------------------------------------------
# Each object has its own stack of return points in globals; a return
# looks up the gosub it came from.

sub _gosub_stack {
    my ($self) = @_;
    my $o = $self->_o;
    my $name = "_gosub_$self->{scope}";
    return ($o->var("${name}_sp"), map { $o->var("${name}_$_") } 0 .. GOSUB_DEPTH - 1);
}

sub _s_gosub {
    my ($self, $s, $o) = @_;
    my ($sp, @slots) = $self->_gosub_stack;
    push @{$self->{gosub}}, my $back = $self->_label('back');
    my $k = scalar @{$self->{gosub}};
    my $pushed = $self->_label('pushed');
    for my $i (0 .. $#slots) {
        my $next = $self->_label('slot');
        $o->_jump($COMPARE{'<>'}[1], $next, $sp, F($i));
        $o->op(opMOVEF_F, F($k), $slots[$i]);
        $o->jump($pushed);
        $o->label($next);
    }
    # too deep: stop the program
    $self->_stop_all($o);
    $o->op(opPROGRAM_STOP, CURRENT_SLOT);
    $o->label($pushed);
    $o->op(opADDF, $sp, F(1), $sp);
    $o->jump($self->_user_label($s->{label}));
    $o->label($back);
}

sub _s_return {
    my ($self, $s, $o) = @_;
    $self->{returns} = 1;
    $o->jump("_return_$self->{scope}");
}

# the code every return jumps to
sub _jump_end {
    my ($self) = @_;
    my $o = $self->_o;
    my ($sp, @slots) = $self->_gosub_stack;
    $self->{pool}{used} = {};
    my $skip = $self->_label('skip');
    $o->jump($skip);
    $o->label("_return_$self->{scope}");
    my $empty = $self->_label('empty');
    $o->_jump($COMPARE{'<'}[1], $empty, $sp, F(0.5));
    $o->op(opSUBF, $sp, F(1), $sp);
    my $k = $self->_temp(4);
    my $got = $self->_label('got');
    for my $i (0 .. $#slots) {
        my $next = $self->_label('slot');
        $o->_jump($COMPARE{'<>'}[1], $next, $sp, F($i));
        $o->op(opMOVEF_F, $slots[$i], $k);
        $o->jump($got);
        $o->label($next);
    }
    $o->label($got);
    my @back = @{$self->{gosub}};
    for my $i (0 .. $#back) {
        $o->_jump($COMPARE{'='}[1], $back[$i], $k, F($i + 1));
    }
    $o->label($empty);
    $o->label($skip);
}

# ---- screen ------------------------------------------------------------------

sub _clear {
    my ($self, $o) = @_;
    $o->op(opUI_DRAW, DRAW_TOPLINE, 0)
      ->op(opUI_DRAW, DRAW_FILLWINDOW, 0, 0, 0)
      ->op(opUI_DRAW, DRAW_UPDATE);
    $o->op(opMOVEF_F, F(1), $self->{cursor});
    my $screen = $self->{screen};
    $o->op(opSTRINGS, STRING_DUPLICATE, LCS(''), $_) for @{$screen->{lines}};
    $o->op(opADDF, $screen->{count}, F(1), $screen->{count});
}

sub _s_clear { my ($self, $s, $o) = @_; $self->_clear($o) }

sub _s_print {
    my ($self, $s, $o) = @_;
    my $cursor = $self->{cursor};
    if (exists $s->{line}) {
        $o->op(opMOVEF_F, F($s->{line}), $cursor);
    } else {
        # past the last line: start again at the top of a clear screen
        my $ok = $self->_label('line');
        $o->_jump($COMPARE{'<'}[1], $ok, $cursor, F(8.5));
        $self->_clear($o);
        $o->label($ok);
    }
    # y = (cursor - 1) * 16
    my $f = $self->_temp(4);
    $o->op(opSUBF, $cursor, F(1), $f)->op(opMULF, $f, F(LINE_HEIGHT), $f);
    my $y = $self->_temp(2);
    $o->op(opMOVEF_16, $f, $y);
    $o->op(opUI_DRAW, DRAW_FILLWINDOW, 0, $y, LINE_HEIGHT);
    my $x = $self->_temp(2);
    $o->op(opMOVEF_16, F(0), $x);
    # the line's text for the mirror, built up in two buffers in turn
    my $width = $self->{screen}{width};
    my @bufs = ($self->_temp($width), $self->_temp($width));
    my $cur = -1;
    my $append = sub {
        my ($source) = @_;
        if ($cur < 0) { $cur = 0; $o->op(opSTRINGS, STRING_DUPLICATE, $source, $bufs[0]) }
        else { my $from = $bufs[$cur]; $cur = 1 - $cur; $o->op(opSTRINGS, STRING_ADD, $from, $source, $bufs[$cur]) }
    };
    for my $v (@{$s->{values}}) {
        if (!ref $v and !_is_number($v)) {
            my $t = _text($v);
            $o->op(opUI_DRAW, DRAW_TEXT, 1, $x, $y, LCS($t));
            if (length $t) {
                $o->op(opADD16, $x, LC(_int(CHAR_WIDTH * length $t, 32767)), $x);
                $append->(LCS($t));
            }
        } else {
            my $text = $self->_temp(NUMBER_SIZE);
            my $size = $self->_temp(2);
            $o->op(opSTRINGS, STRING_VALUE_FORMATTED, $self->_expr($v), LCS('%g'), NUMBER_SIZE, $text);
            $o->op(opUI_DRAW, DRAW_TEXT, 1, $x, $y, $text);
            $o->op(opSTRINGS, STRING_GET_SIZE, $text, $size);
            $o->op(opMUL16, $size, CHAR_WIDTH, $size)->op(opADD16, $x, $size, $x);
            $append->($text);
        }
    }
    $o->op(opUI_DRAW, DRAW_UPDATE);
    $self->_mirror_line($s, $o, $cur < 0 ? LCS('') : $bufs[$cur]);
    $o->op(opADDF, $cursor, F(1), $cursor);
}

# copies the text of a PRINT into its line of the mirror; without AT, the
# cursor (1 to 8 here) picks the line
sub _mirror_line {
    my ($self, $s, $o, $line) = @_;
    my ($lines, $count) = @{$self->{screen}}{qw(lines count)};
    if (exists $s->{line}) {
        $o->op(opSTRINGS, STRING_DUPLICATE, $line, $lines->[$s->{line} - 1]);
    } else {
        my $done = $self->_label('shown');
        for my $i (1 .. SCREEN_LINES - 1) {
            my $next = $self->_label('row');
            $o->_jump($COMPARE{'<>'}[1], $next, $self->{cursor}, F($i));
            $o->op(opSTRINGS, STRING_DUPLICATE, $line, $lines->[$i - 1]);
            $o->jump($done);
            $o->label($next);
        }
        $o->op(opSTRINGS, STRING_DUPLICATE, $line, $lines->[SCREEN_LINES - 1]);
        $o->label($done);
    }
    $o->op(opADDF, $count, F(1), $count);
}

# the sensors a program reads, for the computer to show while it runs:
# ({sensor, port, mode}, ...) in port order. A port read as two kinds of
# sensor is left out (reading it could switch the sensor's mode); so are the
# timer and the buttons.
sub sensor_reads {
    my ($class, $ir) = @_;
    my %found;
    _uses($ir, sub {
        my ($n) = @_;
        my $kind = $n->{sensor};
        $found{$n->{port}}{$kind} = 1 if defined $kind and !ref $kind and defined $n->{port}
            and $kind ne 'button' and $kind ne 'timer';
        return 0;
    });
    my @reads;
    for my $port (sort keys %found) {
        my @kinds = keys %{$found{$port}};
        next unless @kinds == 1;
        my $kind = $kinds[0];
        next unless $kind eq 'rotation' or defined $SENSOR_MODE{$kind};
        push @reads, {sensor => $kind, port => $port, mode => $SENSOR_MODE{$kind}};
    }
    return @reads;
}

# where the computer finds the text on the brick's screen, for programs that
# print: {offset, width, lines} in bytes into the globals, or undef. After
# the SEND slots: a count (float, +1 on every PRINT and CLS), then `lines`
# texts of `width` bytes, wide enough for the longest PRINT.
sub screen_mirror {
    my ($class, $ir) = @_;
    return undef unless _uses($ir, sub { ($_[0]{type} // '') =~ /^(print|clear)$/ });
    my $longest = 0;
    _uses($ir, sub {
        my ($n) = @_;
        if (($n->{type} // '') eq 'print' and ref $n->{values} eq 'ARRAY') {
            my $size = 0;
            $size += (!ref $_ and !_is_number($_)) ? length _text($_) : NUMBER_SIZE - 1 for @{$n->{values}};
            $longest = $size if $size > $longest;
        }
        return 0;
    });
    return {offset => SEND_SLOT * scalar(_boxes($ir, 'send')),
        width => 4 * int(($longest + 4) / 4), lines => SCREEN_LINES};
}

# ---- mailboxes ----------------------------------------------------------------

# the box names of all SEND or RECEIVE statements, sorted
sub _boxes {
    my ($ir, $type) = @_;
    my %seen;
    my $walk;
    $walk = sub {
        my ($n) = @_;
        if (ref $n eq 'ARRAY') { $walk->($_) for @$n }
        elsif (ref $n eq 'HASH') {
            $seen{$n->{box}} = 1 if ($n->{type} // '') eq $type and defined $n->{box};
            $walk->($n->{$_}) for sort keys %$n;
        }
    };
    $walk->($ir);
    my @boxes = sort keys %seen;
    croak "A program can use at most @{[MAX_BOXES]} mailboxes for $type" if @boxes > MAX_BOXES;
    return @boxes;
}

# where the computer finds each SEND box of a program: ([box, offset], ...)
# in bytes into the running program's globals (LEGO::EV3->read_sends)
sub send_slots {
    my ($class, $ir) = @_;
    my $i = 0;
    return map { [$_, SEND_SLOT * $i++] } _boxes($ir, 'send');
}

sub _s_send {
    my ($self, $s, $o) = @_;
    my $slot = $self->{send}{$s->{box}};
    my $v = $s->{value};
    if (!ref $v and !_is_number($v)) {
        $o->op(opSTRINGS, STRING_DUPLICATE, LCS(substr(_text($v), 0, SEND_TEXT - 1)), $slot->{text});
        $o->op(opMOVEF_F, F(2), $slot->{kind});
    } else {
        $o->op(opMOVEF_F, $self->_expr($v), $slot->{number});
        $o->op(opMOVEF_F, F(1), $slot->{kind});
    }
    # the count last: the computer takes the message when it changes
    $o->op(opADDF, $slot->{count}, F(1), $slot->{count});
}

# waits for a message, then puts its number in the variable
sub _s_receive {
    my ($self, $s, $o) = @_;
    my $no = $self->{receive}{$s->{box}};
    $o->op(opMAILBOX_READY, $no);
    $o->op(opMAILBOX_READ, $no, 4, 1, $o->var($s->{var}));
}

# ---- sound, light, waiting ---------------------------------------------------

sub _s_beep {
    my ($self, $s, $o) = @_;
    my $freq = $self->_int16($s->{freq} // 1000);
    my $ms = $self->_int16($s->{ms} // 200);
    $o->op(opSOUND, SOUND_TONE, VOLUME, $freq, $ms)->op(opSOUND_READY);
}

sub _s_sound {
    my ($self, $s, $o) = @_;
    # the built-in sounds, in /home/root/lms2012/sys/ui; a missing file
    # would make SOUND_READY wait forever
    croak "Unknown sound $s->{file}" unless grep { $_ eq $s->{file} } @SOUNDS;
    $o->op(opSOUND, SOUND_PLAY, VOLUME, LCS('ui/' . _text($s->{file})))->op(opSOUND_READY);
}

sub _s_light {
    my ($self, $s, $o) = @_;
    my $p = $LIGHT{$s->{color}} // croak "Unknown light colour $s->{color}";
    $p += $LIGHT_MODE{$s->{mode} // 'steady'} if $p;
    $o->op(opUI_WRITE, LED, $p);
}

sub _s_wait {
    my ($self, $s, $o) = @_;
    my $ms = $self->_int32($s->{ms});
    my $timer = $self->_temp(4);
    $o->op(opTIMER_WAIT, $ms, $timer)->op(opTIMER_READY, $timer);
}

sub _s_wait_button {
    my ($self, $s, $o) = @_;
    my $b = $BUTTON{$s->{button} // 'center'};
    my $state = $self->_temp(1);
    my $timer = $self->_temp(4);
    my $top = $self->_label('btn');
    $o->op(opUI_BUTTON, BUTTON_FLUSH);
    $o->label($top);
    $o->op(opTIMER_WAIT, 20, $timer)->op(opTIMER_READY, $timer);
    $o->op(opUI_BUTTON, BUTTON_SHORTPRESS, $b, $state);
    $o->_jump(0x41, $top, $state);            # JR_FALSE
}

# ---- motors ------------------------------------------------------------------

sub _nos {
    my ($ports) = @_;
    my $m = 0;
    $m |= 1 << (ord($_) - 65) for split //, $ports;
    return $m;
}

# at the end of a program that uses motors: let them coast
sub _stop_all { my ($self, $o) = @_; $o->op(opOUTPUT_STOP, 0, 15, 0) if $self->{motors} }

sub _s_stop {
    my ($self, $s, $o) = @_;
    $o->op(opOUTPUT_STOP, 0, _nos($s->{ports}), $s->{coast} ? 0 : 1);
}

sub _s_motor {
    my ($self, $s, $o) = @_;
    my $nos = _nos($s->{ports});
    my $speed = $self->_speed($s->{speed}, 100);
    if (exists $s->{degrees}) {
        $o->op(opOUTPUT_STEP_SPEED, 0, $nos, $speed, 0, $self->_amount($s->{degrees}), 0, 1)
          ->op(opOUTPUT_READY, 0, $nos);
    } elsif (exists $s->{ms}) {
        $o->op(opOUTPUT_TIME_SPEED, 0, $nos, $speed, 0, $self->_amount($s->{ms}), 0, 1)
          ->op(opOUTPUT_READY, 0, $nos);
    } else {
        $o->op(opOUTPUT_SPEED, 0, $nos, $speed)->op(opOUTPUT_START, 0, $nos);
    }
}

# turn -100..100 in the IR is -200..200 for the firmware: 100 spins on the spot
sub _s_steer {
    my ($self, $s, $o) = @_;
    my $nos = _nos($s->{ports});
    my $speed = $self->_speed($s->{speed}, 100);
    my $turn;
    if (_is_number($s->{turn})) { $turn = LC(_int($s->{turn} * 2, 200)) }
    else {
        my $f = $self->_temp(4);
        $o->op(opMULF, $self->_expr($s->{turn}), F(2), $f);
        $self->_clamp_float($f, 200);
        $o->op(opMOVEF_16, $f, $turn = $self->_temp(2));
    }
    if (exists $s->{ms}) {
        $o->op(opOUTPUT_TIME_SYNC, 0, $nos, $speed, $turn, $self->_amount($s->{ms}), 1);
    } else {
        $o->op(opOUTPUT_STEP_SYNC, 0, $nos, $speed, $turn,
               exists $s->{degrees} ? $self->_amount($s->{degrees}) : 0, 1);
    }
    $o->op(opOUTPUT_READY, 0, $nos) if exists $s->{ms} or exists $s->{degrees};
}

# a motor speed: an int8 within -limit..limit
sub _speed {
    my ($self, $e, $limit) = @_;
    return LC(_int($e, $limit)) if _is_number($e);
    my $f = $self->_temp(4);
    $self->_o->op(opMOVEF_F, $self->_expr($e), $f);
    $self->_clamp_float($f, $limit);
    my $b = $self->_temp(1);
    $self->_o->op(opMOVEF_8, $f, $b);
    return $b;
}

# degrees or milliseconds: a positive int32
sub _amount {
    my ($self, $e) = @_;
    return LC(abs _int($e, 2147483647)) if _is_number($e);
    my $f = $self->_temp(4);
    $self->_o->op(opMATH, MATH_ABS, $self->_expr($e), $f);
    my $i = $self->_temp(4);
    $self->_o->op(opMOVEF_32, $f, $i);
    return $i;
}

# a number constant for an integer parameter: kept within -limit..limit and
# truncated towards zero, as MOVEF_8/16/32 do when the program runs
sub _int {
    my ($v, $limit) = @_;
    $v = $v > $limit ? $limit : $v < -$limit ? -$limit : $v;
    return int $v;
}

# text for the brick: one byte per character; others become "?"
sub _text { my ($s) = @_; $s =~ s/[^\x00-\xFF]/?/g; return $s }

sub _clamp_float {
    my ($self, $f, $limit) = @_;
    my $o = $self->_o;
    my ($low, $ok) = ($self->_label('low'), $self->_label('ok'));
    $o->_jump($COMPARE{'<='}[1], $low, $f, F($limit));
    $o->op(opMOVEF_F, F($limit), $f);
    $o->label($low);
    $o->_jump($COMPARE{'>='}[1], $ok, $f, F(-$limit));
    $o->op(opMOVEF_F, F(-$limit), $f);
    $o->label($ok);
}

# ---- expressions -------------------------------------------------------------

# a JSON number (not a string that looks like one)
sub _is_number {
    my ($v) = @_;
    return 0 if ref $v or !defined $v;
    my $flags = B::svref_2object(\$v)->FLAGS;
    return ($flags & (B::SVp_IOK | B::SVp_NOK)) && !($flags & B::SVp_POK) ? 1 : 0;
}

# a float constant: the 4 bytes of the IEEE 754 single
sub F {
    my ($v) = @_;
    my $bits = unpack 'l<', pack 'f<', $v;
    return $bits == 0 ? LC0(0) : LC4($bits);
}

sub _int16 { my ($self, $e) = @_; return $self->_int_param($e, 2, opMOVEF_16, 32767) }
sub _int32 { my ($self, $e) = @_; return $self->_int_param($e, 4, opMOVEF_32, 2147483647) }

sub _int_param {
    my ($self, $e, $size, $op, $limit) = @_;
    return LC(_int($e, $limit)) if _is_number($e);
    my $t = $self->_temp($size);
    $self->_o->op($op, $self->_expr($e), $t);
    return $t;
}

# returns a float parameter holding the value: a constant, a variable or a temp
sub _expr {
    my ($self, $e) = @_;
    my $o = $self->_o;
    return F($e) unless ref $e;
    return $o->var($e->{var}) if exists $e->{var};

    my $r = $self->_temp(4);
    if (exists $e->{op}) {
        my $op = $e->{op};
        if ($ARITH{$op}) {
            my ($a, $b) = ($self->_expr($e->{left}), $self->_expr($e->{right}));
            $o->op($ARITH{$op}, $a, $b, $r);
        } elsif ($op eq 'mod') {
            my ($a, $b) = ($self->_expr($e->{left}), $self->_expr($e->{right}));
            $o->op(opMATH, MATH_MOD, $a, $b, $r);
        } elsif ($op eq 'neg') {
            $o->op(opMATH, MATH_NEGATE, $self->_expr($e->{value}), $r);
        } elsif ($COMPARE{$op}) {
            my ($a, $b) = ($self->_expr($e->{left}), $self->_expr($e->{right}));
            my $flag = $self->_temp(1);
            $o->op($COMPARE{$op}[0], $a, $b, $flag)->op(opMOVE8_F, $flag, $r);
        } else {
            # and, or, not: 1 or 0
            my $false = $self->_label('false');
            my $done = $self->_label('bool');
            $self->_jump_unless($e, $false);
            $o->op(opMOVEF_F, F(1), $r)->jump($done);
            $o->label($false);
            $o->op(opMOVEF_F, F(0), $r);
            $o->label($done);
        }
    } elsif (exists $e->{random}) {
        my $max = $self->_temp(2);
        $o->op(opMOVEF_16, $self->_expr($e->{random}), $max);
        my $v = $self->_temp(2);
        $o->op(opRANDOM, 1, $max, $v)->op(opMOVE16_F, $v, $r);
    } elsif (exists $e->{sensor}) {
        my $kind = $e->{sensor};
        if ($kind eq 'timer') {
            my $t = $self->_temp(4);
            $o->op(opTIMER_READ, $t)->op(opMOVE32_F, $t, $r)->op(opSUBF, $r, $self->{start}, $r);
        } elsif ($kind eq 'button') {
            my $flag = $self->_temp(1);
            $o->op(opUI_BUTTON, BUTTON_PRESSED, $BUTTON{$e->{button}}, $flag)->op(opMOVE8_F, $flag, $r);
        } elsif ($kind eq 'rotation') {
            my $t = $self->_temp(4);
            $o->op(opOUTPUT_GET_COUNT, 0, ord($e->{port}) - 65, $t)->op(opMOVE32_F, $t, $r);
        } else {
            my $mode = $SENSOR_MODE{$kind} // croak "Unknown sensor $kind";
            $o->op(opINPUT_DEVICE, READY_SI, 0, $e->{port} - 1, 0, $mode, 1, $r);
        }
    } else {
        croak 'Unknown expression';
    }
    return $r;
}

# jump to $label when the condition is false (0)
sub _jump_unless {
    my ($self, $e, $label) = @_;
    my $o = $self->_o;
    if (ref $e and exists $e->{op}) {
        my $op = $e->{op};
        if ($COMPARE{$op}) {
            my ($a, $b) = ($self->_expr($e->{left}), $self->_expr($e->{right}));
            return $o->_jump($COMPARE{$NEGATE{$op}}[1], $label, $a, $b);
        }
        if ($op eq 'and') {
            $self->_jump_unless($e->{left}, $label);
            return $self->_jump_unless($e->{right}, $label);
        }
        if ($op eq 'or') {
            my $true = $self->_label('or');
            $self->_jump_if($e->{left}, $true);
            $self->_jump_unless($e->{right}, $label);
            return $o->label($true);
        }
        return $self->_jump_if($e->{value}, $label) if $op eq 'not';
    }
    return $o->_jump($COMPARE{'='}[1], $label, $self->_expr($e), F(0));
}

# jump to $label when the condition is true (not 0)
sub _jump_if {
    my ($self, $e, $label) = @_;
    my $o = $self->_o;
    if (ref $e and exists $e->{op}) {
        my $op = $e->{op};
        if ($COMPARE{$op}) {
            my ($a, $b) = ($self->_expr($e->{left}), $self->_expr($e->{right}));
            return $o->_jump($COMPARE{$op}[1], $label, $a, $b);
        }
        if ($op eq 'or') {
            $self->_jump_if($e->{left}, $label);
            return $self->_jump_if($e->{right}, $label);
        }
        if ($op eq 'and') {
            my $false = $self->_label('and');
            $self->_jump_unless($e->{left}, $false);
            $self->_jump_if($e->{right}, $label);
            return $o->label($false);
        }
        return $self->_jump_unless($e->{value}, $label) if $op eq 'not';
    }
    return $o->_jump($COMPARE{'<>'}[1], $label, $self->_expr($e), F(0));
}

1;
