use strict; use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use JSON::PP ();
use LEGO::EV3::Compiler;

my $programs = "$FindBin::Bin/../mindstorms-basic/programs";
sub slurp { my ($f, $layer) = @_; open my $fh, "<$layer", $f or die "$f: $!"; local $/; return scalar <$fh> }
sub hexes { my $h = unpack 'H*', shift; $h =~ s/(..)(?!$)/$1 /g; return $h }
sub code {
    # the code of the main object of a one-object program, without OBJECT_END
    my ($body, %extra) = @_;
    my $image = LEGO::EV3::Compiler->compile({version => 1, body => $body, %extra})->image;
    return hexes(substr($image, 28, -1));
}

# float constants are the IEEE 754 bits
is hexes(${LEGO::EV3::Compiler::F(4)}), '83 00 00 80 40', '4.0 as float bits';
is hexes(${LEGO::EV3::Compiler::F(-2.5)}), '83 00 00 20 c0', '-2.5 as float bits';
is hexes(${LEGO::EV3::Compiler::F(0)}), '00', '0.0 is all zero bits';

is code([{type => 'set', var => 'X', value => 2.5}]), '3f 83 00 00 20 40 60', 'set from a constant';
is code([{type => 'set', var => 'X', value => {op => '+', left => {var => 'X'}, right => 1}}]),
    '13 60 83 00 00 80 3f 40 3f 40 60', 'arithmetic goes through a temp';
is code([{type => 'motor', ports => 'BC', speed => 150}]),
    'a5 00 06 81 64 a6 00 06 a3 00 0f 00', 'speed is clamped; motors coast at the end';
is code([{type => 'motor', ports => 'A', speed => -30, degrees => -360}]),
    'ae 00 01 22 00 82 68 01 00 01 aa 00 01 a3 00 0f 00', 'degrees are positive, then wait';
is code([{type => 'light', color => 'red', mode => 'pulse'}, {type => 'light', color => 'off', mode => 'flash'}]),
    '82 1b 08 82 1b 00', 'light patterns';
is code([{type => 'if', cond => {op => '<', left => {sensor => 'distance', port => 4}, right => 20},
          then => [{type => 'beep'}]}]),
    '99 1d 00 03 00 00 01 40 7b 40 83 00 00 a0 41 82 0a 00 94 01 1e 82 e8 03 82 c8 00 96',
    'IF jumps past the body on the opposite comparison';

# procedures are subroutine objects, created in name order
my $image = LEGO::EV3::Compiler->compile({version => 1, body => [{type => 'call', name => 'B'}],
    procedures => {B => [{type => 'clear'}], A => [{type => 'end'}]}})->image;
my ($size, $version, $objects, $globals) = unpack 'x4 V v v V', $image;
is $objects, 3, 'main and two subroutines';
my @headers = map { [unpack 'V v v V', substr($image, 16 + 12 * $_, 12)] } 0 .. 2;
is_deeply [map { $_->[2] } @headers], [0, 1, 1], 'subroutines wait to be called';
is substr($image, $headers[2][0], 1), "\x00", 'a subroutine starts with its parameter count';
like hexes(substr($image, $headers[0][0], $headers[1][0] - $headers[0][0])), qr/^(\S\S )*09 82 03 00 00 /,
    'CALL the object of procedure B (id 3)';
is substr($image, $headers[2][0] - 2, 2), "\x08\x0A", 'subroutines end with RETURN';

# the example programs give the bytes in programs/*.rbf, which the
# JavaScript compiler must match
for my $json (sort glob "$programs/*.json") {
    (my $name = $json) =~ s{.*/|\.json$}{}g;
    my $ir = JSON::PP->new->decode(slurp($json, ':encoding(UTF-8)'));
    my $rbf = eval { LEGO::EV3::Compiler->compile($ir)->image };
    if (-e "$programs/$name.rbf") {
        ok defined $rbf && $rbf eq slurp("$programs/$name.rbf", ':raw'), "$name compiles to $name.rbf"
            or diag $@;
    } else {
        fail "$name.rbf is missing";
    }
}

# SEND slots come first in the globals, 44 bytes each, in box name order
{
    my $p = LEGO::EV3::Compiler->compile({version => 1, body => [
        {type => 'send', box => 'zebra', value => 1},
        {type => 'send', box => 'apple', value => 'hi'},
        {type => 'set', var => 'X', value => 2},
        {type => 'receive', box => 'in', var => 'X'}]});
    my $image = $p->image;
    is unpack('V', substr($image, 12, 4)), 2 * 44 + 4, 'two SEND slots, then the variable';
    # MAILBOX_OPEN 0, "in", DATA_F, 0, 0
    like $image, qr/\xD8\x00\x84in\x00\x03\x00\x00/, 'RECEIVE opens its mailbox';
    # STRINGS DUPLICATE "hi" into apple's text (offset 12)
    like $image, qr/\x7D\x05\x84hi\x00\x6C/, 'text goes into the first slot';
    eval { LEGO::EV3::Compiler->compile({version => 1, body => [map { {type => 'send', box => "b$_", value => 1} } 1 .. 9]}) };
    like $@, qr/at most 8 mailboxes/, 'at most 8 SEND boxes';
}

# the screen mirror follows the SEND slots: a count, then 8 lines as wide
# as the longest PRINT (a number is up to 15 characters, plus the 0)
{
    my $ir = {version => 1, body => [
        {type => 'send', box => 'a', value => 1},
        {type => 'print', line => 3, values => ['hi']},
        {type => 'print', values => [{op => '+', left => 1, right => 2}]}]};
    is_deeply(LEGO::EV3::Compiler->screen_mirror($ir), {offset => 44, width => 16, lines => 8}, 'where the mirror is');
    is(LEGO::EV3::Compiler->screen_mirror({version => 1, body => [{type => 'beep'}]}), undef, 'no PRINT, no mirror');
    my $image = LEGO::EV3::Compiler->compile($ir)->image;
    is unpack('V', substr($image, 12, 4)), 44 + 4 + 8 * 16 + 4, 'SEND slot, mirror, then the line cursor';
    # CLS: STRINGS DUPLICATE "" into line 1 (offset 48)
    like $image, qr/\x7D\x05\x84\x00\xE1\x30/, 'CLS empties the mirror';
    # PRINT AT 3: its text goes into line 3 (offset 80)
    like $image, qr/\x7D\x05\x84hi\x00[\x40-\x5F]\x84\x00\x7D\x05[\x40-\x5F]\xE1\x50/, 'PRINT AT 3 writes line 3';
    # PRINT: the cursor picks the line, the last one at offset 160
    like $image, qr/\x7D\x05[\x40-\x5F]\xE1\xA0/, 'PRINT can write line 8';
}

# the sensors the computer reads while the program runs
{
    my $set = sub { {type => 'set', var => 'X', value => {sensor => $_[0], port => $_[1]}} };
    my @reads = LEGO::EV3::Compiler->sensor_reads({version => 1, body => [
        $set->('rotation', 'B'), $set->('distance', 4), $set->('touch', 1),
        $set->('color', 3), $set->('reflect', 3), {type => 'set', var => 'T', value => {sensor => 'timer'}}]});
    is_deeply \@reads, [{sensor => 'touch', port => 1, mode => 0}, {sensor => 'distance', port => 4, mode => 0},
        {sensor => 'rotation', port => 'B', mode => undef}], 'sensor reads, without a port read two ways';
}

done_testing;
