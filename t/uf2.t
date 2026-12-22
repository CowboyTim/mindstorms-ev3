use strict; use warnings;

use FindBin;
use lib "$FindBin::Bin/../lib";

use Test::More;
use LEGO::EV3::UF2;

# one file container block, as MakeCode writes them
sub block {
    my ($name, $addr, $payload, $fsize, %o) = @_;
    my $b = pack('V8', 0x0A324655, 0x9E5D5157, $o{flags} // 0x1000, $addr, length $payload, 0, 0, $fsize)
          . $payload . $name . "\0";
    $b .= "\0" x (508 - length $b);
    return $b . pack('V', 0x0AB16F30);
}

my $elf = join '', map { chr($_ % 251) } 0 .. 699;
my $uf2 = block('Projects/T.elf', 0, substr($elf, 0, 256), 700)
        . block('Projects/T.elf', 256, substr($elf, 256, 256), 700)
        . block('Projects/T.elf', 512, substr($elf, 512), 700)
        . block('Projects/T.rbf', 0, "LEGO" . "\0" x 252, 10);

my @f = LEGO::EV3::UF2->parse($uf2);
is scalar(@f), 2, 'two files';
is $f[0]{name}, 'Projects/T.elf', 'first file name';
is $f[0]{data}, $elf, 'file from three blocks';
is $f[1]{data}, "LEGO" . "\0" x 6, 'padded block cut to the file size';

is(LEGO::EV3::UF2->remote_path('Projects/T.elf'), '../prjs/BrkProg_SAVE/T.elf', 'Projects maps to BrkProg_SAVE');

eval { LEGO::EV3::UF2->parse(substr($uf2, 0, 100)) };
like $@, qr/multiple of 512/, 'truncated file';
eval { LEGO::EV3::UF2->parse(block('../../etc/x', 0, 'x', 1)) };
like $@, qr/Unsafe file name/, 'path traversal refused';
eval { LEGO::EV3::UF2->parse(block('x', 0, 'x', 1, flags => 0)) };
like $@, qr/not a file container/, 'flash UF2 refused';
(my $bad = $uf2) =~ s/^..../XXXX/s;
eval { LEGO::EV3::UF2->parse($bad) };
like $@, qr/Bad UF2 magic/, 'bad magic';

done_testing;
