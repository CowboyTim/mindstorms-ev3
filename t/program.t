use strict; use warnings;

use FindBin;
use lib "$FindBin::Bin/../lib";

use Test::More;
use LEGO::EV3::Program;
use LEGO::EV3::Command qw(LC1 LCS);
use LEGO::EV3::UF2;

sub hex_of { unpack 'H*', shift }

# MakeCode's launcher, rebuilt: shows a text, runs the .elf, waits, shows Bye!
# (MakeCode writes strings as 0x80 + text + NUL, the old string encoding)
sub old_str { my $s = shift; return bless \("\x80$s\0"), 'LEGO::EV3::Param' }
my $p = LEGO::EV3::Program->new;
$p->{locals} = 14;
my $lv = sub { bless \(pack 'C', 0x40 | shift), 'LEGO::EV3::Param' };
$p->op(0x82, 27, 3)
  ->op(0x84, 5, 1, LC1(48), LC1(62), old_str('Starting...'))->op(0x84, 0)
  ->op(0x60, old_str('../prjs/BrkProg_SAVE/TryTIM.elf'), $lv->(4))
  ->op(0x85, LC1(100), $lv->(8))->op(0x86, $lv->(8))
  ->op(0x84, 5, 1, LC1(48), LC1(62), old_str('Bye!'))->op(0x84, 0);
my ($makecode) = grep { $_->{name} =~ /\.rbf$/ } LEGO::EV3::UF2->read_file("$FindBin::Bin/data/TryTIM-launcher.uf2");
is hex_of($p->image), hex_of($makecode->{data}), 'rebuilt MakeCode launcher is identical';

# header
my $q = LEGO::EV3::Program->new;
my $x = $q->var('x');
$q->set($x, 3);
my $img = $q->image;
is substr($img, 0, 4), 'LEGO', 'signature';
is_deeply [unpack 'VvvV', substr($img, 4, 12)], [length $img, 0x6D, 1, 4], 'image header: size, version, 1 object, 4 globals';
is_deeply [unpack 'VvvV', substr($img, 16, 12)], [28, 0, 0, 4], 'object header: code at 28, 4 locals';
is hex_of(substr($img, 28)), '3b830300000040' . '3f4060' . '0a', 'MOVE32_F 3 -> temp, MOVEF_F temp -> x, OBJECT_END';

# jumps: offset counts from the end of the jump instruction
my $j = LEGO::EV3::Program->new;
$j->label('top')->op(0x01)->jump('top');          # opNOP, JR top
is hex_of(substr($j->image, 28)), '01' . '40' . '82fbff' . '0a', 'backward jump -5';
my $k = LEGO::EV3::Program->new;
$k->jump('end')->op(0x01)->label('end');
is hex_of(substr($k->image, 28)), '40' . '820100' . '01' . '0a', 'forward jump +1';

my $c = LEGO::EV3::Program->new;
my $n = $c->var('n');
$c->label('loop')->add($n, 1)->jump_if('LT', $n, 5, 'loop');
my $code = substr($c->image, 28);
like hex_of($code), qr/^3b830100000040 13604060 3b830500000044 676044 82e8ff 0a$/x, 'counting loop';

eval { LEGO::EV3::Program->new->jump('nowhere')->image };
like $@, qr/Undefined label: nowhere/, 'undefined label';
eval { LEGO::EV3::Program->new->label('a')->label('a') };
like $@, qr/defined twice/, 'duplicate label';

# statements encode as expected
my $s = LEGO::EV3::Program->new;
$s->light('orange')->beep(10, 440, 100)->motor('BC', 50)->stop('BC', 1);
is hex_of(substr($s->image, 28)), '821b03' . '94010a82b8018164' . '96' . 'a500068132' . 'a60006' . 'a3000601' . '0a', 'light, beep, motors';

# uf2 round trip
my ($f) = LEGO::EV3::UF2->parse($c->uf2('Count'));
is $f->{name}, 'Projects/Count.rbf', 'uf2 file name';
is $f->{data}, $c->image, 'uf2 holds the image';

done_testing;
