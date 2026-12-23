package LEGO::EV3::Program;

# Build EV3 programs (.rbf), the bytecode the LEGO firmware runs itself:
# an assembler with labels, jumps and variables, plus kid-sized statements
# (print, light, beep, wait, motors, sensors, buttons). Programs written
# this way run inside the brick's own software, so it stays reachable over
# bluetooth while they run.
#
#   my $p = LEGO::EV3::Program->new;
#   my $n = $p->var('n');
#   $p->clear->light('orange')->set($n, 0);
#   $p->label('loop');
#   $p->print(1, "count:")->print_number(2, $n)->beep(10, 440, 100)->wait(500);
#   $p->add($n, 1)->jump_if('LT', $n, 5, 'loop');
#   my $rbf = $p->image;

use strict; use warnings;

use Carp qw(croak);
use LEGO::EV3::Command qw(LC LC2 LC4 LCS);

# opcodes (lms2012 bytecodes.h) used by programs
use constant {
    opRETURN       => 0x08,
    opCALL         => 0x09,
    opOBJECT_END   => 0x0A,
    opMOVE32_F     => 0x3B,
    opMOVEF_F      => 0x3F,
    opJR           => 0x40,
    opJR_FALSE     => 0x41,
    opJR_TRUE      => 0x42,
    opADDF         => 0x13,
    opSUBF         => 0x17,
    opMULF         => 0x1B,
    opDIVF         => 0x1F,
    opUI_WRITE     => 0x82,
    opUI_BUTTON    => 0x83,
    opUI_DRAW      => 0x84,
    opTIMER_WAIT   => 0x85,
    opTIMER_READY  => 0x86,
    opSOUND        => 0x94,
    opSOUND_READY  => 0x96,
    opINPUT_DEVICE => 0x99,
    opOUTPUT_STOP  => 0xA3,
    opOUTPUT_SPEED => 0xA5,
    opOUTPUT_START => 0xA6,
};

# compare-and-jump on floats: opJR_<cmp>F
my %JR_F = (LT => 0x67, GT => 0x6B, EQ => 0x6F, NEQ => 0x73, LTEQ => 0x77, GTEQ => 0x7B);

use constant {
    IMAGE_HEADER  => 16,        # LEGO, image size, version, objects, globals
    OBJECT_HEADER => 12,        # offset, owner, triggers, locals
    VERSION       => 0x006D,    # bytecode version, as the firmware's own programs
    LINE_HEIGHT   => 16,        # pixels per text line, normal font
};

sub _raw { my $b = shift; return bless \$b, 'LEGO::EV3::Param' }

sub new {
    my ($class, %opt) = @_;
    # globals and variables are shared with the subroutine objects
    return bless {code => '', locals => 0, labels => {}, fixups => [], temps => 0,
                  shared => {globals => 0, vars => {}}, subs => []}, $class;
}

# a subroutine object (SUBCALL) with its own code, labels and locals; it
# shares the program's variables. Run it with call($sub).
sub subroutine {
    my ($self) = @_;
    croak "Subroutines belong to the main program" if $self->{id};
    # the code starts with the number of parameters: none
    my $sub = bless {code => "\x00", locals => 0, labels => {}, fixups => [], temps => 0,
                     shared => $self->{shared}, id => 2 + @{$self->{subs}}}, ref $self;
    push @{$self->{subs}}, $sub;
    return $sub;
}

sub call {
    my ($self, $sub) = @_;
    return $self->op(opCALL, LC2($sub->{id}), 0);
}

# ---- assembler ---------------------------------------------------------------

sub _param {
    my ($p) = @_;
    return ref $p eq 'LEGO::EV3::Param' ? $$p : ${LC($p)};
}

# append an opcode with its parameters; plain integers become constants
sub op {
    my ($self, $opcode, @params) = @_;
    $self->{code} .= pack('C', $opcode) . join('', map { _param($_) } @params);
    return $self;
}

sub _gv { my $i = shift; return _raw($i <= 31 ? pack('C', 0x60 | $i) : $i <= 255 ? pack('CC', 0xE1, $i) : pack('Cv', 0xE2, $i)) }
sub _lv { my $i = shift; return _raw($i <= 31 ? pack('C', 0x40 | $i) : $i <= 255 ? pack('CC', 0xC1, $i) : pack('Cv', 0xC2, $i)) }

sub _alloc {
    my ($self, $space, $size, $align) = @_;
    $align //= $size;
    my $owner = $space eq 'globals' ? $self->{shared} : $self;
    my $off = $owner->{$space};
    $off += $align - $off % $align if $align > 1 and $off % $align;
    $owner->{$space} = $off + $size;
    return $off;
}

# a named program variable (a float, 4 bytes, in the global space)
sub var {
    my ($self, $name) = @_;
    return $self->{shared}{vars}{$name} //= _gv($self->_alloc('globals', 4));
}

# global space of any size, 4-byte aligned (mailbox slots)
sub global {
    my ($self, $size) = @_;
    return _gv($self->_alloc('globals', $size, 4));
}

# scratch space in the local space: float/int32 (4 bytes) or int8 (1 byte)
sub temp {
    my ($self, $size) = @_;
    return _lv($self->_alloc('locals', $size // 4));
}

# a float parameter: a variable as it is, a number moved into a temp
sub num {
    my ($self, $v) = @_;
    return $v if ref $v eq 'LEGO::EV3::Param';
    croak "Not an integer: $v" unless $v =~ /^-?\d+$/;
    my $t = $self->temp(4);
    $self->op(opMOVE32_F, LC4($v), $t);
    return $t;
}

sub label {
    my ($self, $name) = @_;
    croak "Label defined twice: $name" if exists $self->{labels}{$name};
    $self->{labels}{$name} = length $self->{code};
    return $self;
}

# a fresh label name, for the statements below
sub new_label { my ($self, $hint) = @_; return sprintf '_%s%d', $hint // 'L', ++$self->{temps} }

# jumps are relative to the end of the jump instruction; the offset is
# always encoded as LC2, so its size is known before the target is
sub _jump {
    my ($self, $opcode, $label, @params) = @_;
    $self->op($opcode, @params);
    $self->{code} .= "\x82\0\0";
    push @{$self->{fixups}}, [length($self->{code}) - 2, $label];
    return $self;
}

sub jump { my ($self, $label) = @_; return $self->_jump(opJR, $label) }

# jump when $a <cmp> $b, numbers or variables; cmp LT GT EQ NEQ LTEQ GTEQ
sub jump_if {
    my ($self, $cmp, $a, $b, $label) = @_;
    my $op = $JR_F{uc $cmp} // croak "Unknown comparison: $cmp";
    my ($pa, $pb) = ($self->num($a), $self->num($b));
    return $self->_jump($op, $label, $pa, $pb);
}

# an object's code with its jumps filled in
sub _object_code {
    my ($self) = @_;
    my $code = $self->{code} . ($self->{id} ? pack('C', opRETURN) : '') . pack('C', opOBJECT_END);
    for my $f (@{$self->{fixups}}) {
        my ($at, $label) = @$f;
        my $target = $self->{labels}{$label} // croak "Undefined label: $label";
        my $offset = $target - ($at + 2);
        croak "Jump too far: $offset" if $offset < -32768 or $offset > 32767;
        substr($code, $at, 2) = pack 's<', $offset;
    }
    return $code;
}

# the program image (.rbf): the main thread, then the subroutines
sub image {
    my ($self) = @_;
    croak "Build the image from the main program" if $self->{id};
    my @objects = ($self, @{$self->{subs}});
    my $offset = IMAGE_HEADER + OBJECT_HEADER * @objects;
    my ($headers, $codes) = ('', '');
    for my $o (@objects) {
        my $code = $o->_object_code;
        # a thread starts running; a subroutine (trigger count 1) waits for a call
        $headers .= pack('VvvV', $offset, 0, $o->{id} ? 1 : 0, $o->{locals});
        $codes .= $code;
        $offset += length $code;
    }
    return 'LEGO' . pack('VvvV', $offset, VERSION, scalar @objects, $self->{shared}{globals})
         . $headers . $codes;
}

# ---- statements --------------------------------------------------------------

sub set {
    my ($self, $var, $value) = @_;
    return $self->op(opMOVEF_F, $self->num($value), $var);
}

sub _math { my ($self, $op, $var, $v) = @_; return $self->op($op, $var, $self->num($v), $var) }
sub add      { my ($s, $var, $v) = @_; return $s->_math(opADDF, $var, $v) }
sub subtract { my ($s, $var, $v) = @_; return $s->_math(opSUBF, $var, $v) }
sub multiply { my ($s, $var, $v) = @_; return $s->_math(opMULF, $var, $v) }
sub divide   { my ($s, $var, $v) = @_; return $s->_math(opDIVF, $var, $v) }

# display: take over the whole screen (no top line), lines 1..8
sub clear {
    my ($self) = @_;
    return $self->op(opUI_DRAW, 18, 0)              # TOPLINE off
                ->op(opUI_DRAW, 19, 0, 0, 0)        # FILLWINDOW background, all
                ->op(opUI_DRAW, 0);                 # UPDATE
}

sub _y { my $line = shift; croak "Line must be 1..8" if $line < 1 or $line > 8; return ($line - 1) * LINE_HEIGHT }

sub print {
    my ($self, $line, $text) = @_;
    my $y = _y($line);
    return $self->op(opUI_DRAW, 19, 0, $y, LINE_HEIGHT)   # clear the line
                ->op(opUI_DRAW, 5, 1, 0, $y, LCS($text))  # TEXT
                ->op(opUI_DRAW, 0);
}

sub print_number {
    my ($self, $line, $value, $x) = @_;
    my $y = _y($line);
    $self->op(opUI_DRAW, 19, 0, $y, LINE_HEIGHT) unless defined $x;
    return $self->op(opUI_DRAW, 8, 1, $x // 0, $y, $self->num($value), 8, 0)   # VALUE, 8 figures, 0 decimals
                ->op(opUI_DRAW, 0);
}

my %LED = (off => 0, green => 1, red => 2, orange => 3, green_flash => 4, red_flash => 5,
           orange_flash => 6, green_pulse => 7, red_pulse => 8, orange_pulse => 9);

sub light {
    my ($self, $pattern) = @_;
    my $p = $pattern =~ /^\d+$/ ? $pattern : $LED{$pattern} // croak "Unknown light: $pattern";
    return $self->op(opUI_WRITE, 27, $p);
}

sub beep {
    my ($self, $volume, $freq, $ms) = @_;
    return $self->op(opSOUND, 1, $volume // 10, $freq // 1000, $ms // 200)->op(opSOUND_READY);
}

sub wait {
    my ($self, $ms) = @_;
    my $timer = $self->temp(4);
    return $self->op(opTIMER_WAIT, LC4($ms), $timer)->op(opTIMER_READY, $timer);
}

my %BUTTON = (up => 1, enter => 2, down => 3, right => 4, left => 5, back => 6, any => 7);

# wait until a button is pressed and released
sub wait_button {
    my ($self, $button) = @_;
    my $b = $BUTTON{$button // 'any'} // croak "Unknown button: $button";
    my $state = $self->temp(1);
    my $top = $self->new_label('btn');
    $self->op(opUI_BUTTON, 4);                       # FLUSH
    $self->label($top);
    $self->wait(20);
    $self->op(opUI_BUTTON, 1, $b, $state);           # SHORTPRESS
    return $self->_jump(opJR_FALSE, $top, $state);
}

sub _ports {
    my $p = uc shift;
    my $m = 0;
    for (split //, $p) { croak "Unknown motor port: $_" unless /^[A-D]$/; $m |= 1 << (ord($_) - 65) }
    return $m;
}

sub motor {
    my ($self, $ports, $speed) = @_;
    my $m = _ports($ports);
    return $self->op(opOUTPUT_SPEED, 0, $m, $speed)->op(opOUTPUT_START, 0, $m);
}

sub stop {
    my ($self, $ports, $brake) = @_;
    return $self->op(opOUTPUT_STOP, 0, _ports($ports // 'ABCD'), $brake ? 1 : 0);
}

# read a sensor (port 1..4) in a mode into a variable, in SI units
sub read_sensor {
    my ($self, $var, $port, $mode) = @_;
    croak "Sensor port must be 1..4" unless $port =~ /^[1-4]$/;
    return $self->op(opINPUT_DEVICE, 29, 0, $port - 1, 0, $mode // -1, 1, $var);   # READY_SI
}

# ---- files -------------------------------------------------------------------

# a .uf2 for the brick's USB drive, holding Projects/$name.rbf
sub uf2 {
    my ($self, $name) = @_;
    require LEGO::EV3::UF2;
    return LEGO::EV3::UF2->build(["Projects/$name.rbf" => $self->image]);
}

1;
