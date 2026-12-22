use strict; use warnings;

use FindBin;
use lib "$FindBin::Bin/../lib";

use Test::More;
use LEGO::EV3;
use LEGO::EV3::Command qw(:all);

# a transport that records sent frames and plays back queued replies
package MockTransport {
    sub new { bless {sent => [], replies => []}, shift }
    sub send_frame {
        my ($s, $f) = @_;
        push @{$s->{sent}}, $f;
        my $r = shift @{$s->{replies}};
        return unless defined $r;
        $r = $r->($f) if ref $r eq "CODE";
        push @{$s->{pending}}, ref $r eq "ARRAY" ? @$r : $r;
        return;
    }
    sub read_frame { my ($s) = @_; my $f = shift @{$s->{pending}}; die "no reply queued\n" unless defined $f; return $f }
    sub pending { my ($s) = @_; return scalar @{$s->{pending} // []} }
    sub close {}
}

sub hex_of { unpack 'H*', shift }
sub frame  { my $m = shift; return pack('v', length $m) . $m }
# a direct reply to the command in $sent with $globals
sub ok_reply { my $g = shift // ''; return sub { my $c = unpack 'v', substr($_[0], 2, 2); frame(pack('vC', $c, 0x02) . $g) } }
sub sys_reply { my ($st, $data) = @_; return sub { my ($c, undef, $cmd) = unpack 'vCC', substr($_[0], 2); frame(pack('vCCC', $c, 0x03, $cmd, $st) . ($data // '')) } }

# ---- parameter encoding ----
is hex_of(${LC(0)}),    '00',         'LC0 0';
is hex_of(${LC(-1)}),   '3f',         'LC0 -1';
is hex_of(${LC(31)}),   '1f',         'LC0 31';
is hex_of(${LC(32)}),   '8120',       'LC1 32';
is hex_of(${LC(-100)}), '819c',       'LC1 -100';
is hex_of(${LC(1000)}), '82e803',     'LC2 1000';
is hex_of(${LC(100000)}), '83a0860100', 'LC4 100000';
is hex_of(${LCS("ab")}), '84616200',  'LCS';
is hex_of(${GV0(4)}),   '64',         'GV0';
is hex_of(${LV0(4)}),   '44',         'LV0';
is hex_of(${LC2(100)}), '826400',     'LC2 forced';

# ---- command builder ----
my $c = LEGO::EV3::Command->new;
my $g1 = $c->reply('int8');
my $g2 = $c->reply('int32');
my $g3 = $c->reply_string(5);
is hex_of($$g1), '60', 'first global at 0';
is hex_of($$g2), '64', 'int32 aligned to 4';
is hex_of($$g3), '68', 'string after int32';
is $c->globals, 13, 'global size';
is hex_of($c->header_alloc), '0d00', 'header allocation';
my $s1 = $c->scratch(4); my $s2 = $c->scratch(4);
is hex_of($c->header_alloc), '0d20', 'header with 8 locals';
is_deeply [$c->decode(pack('cx3l<a5', -5, 123456, "hi"))], [-5, 123456, 'hi'], 'decode reply';

# ---- the tone frame ----
my $t = MockTransport->new;
my $ev3 = LEGO::EV3->new(transport => $t);
$ev3->play_tone(2, 1000, 100);
is hex_of($t->{sent}[0]), '0d00000080000094010282e8038164', 'tone frame, shortest encodings';

# ---- direct reply decoding ----
push @{$t->{replies}}, ok_reply(pack 'f<', 8.25);
is $ev3->battery_voltage, 8.25, 'battery voltage';
like hex_of($t->{sent}[-1]), qr/^08000100000400810160$/, 'battery frame: reply type, 4 globals';

push @{$t->{replies}}, ok_reply("V1.10E\0" . "\0" x 25);
is $ev3->firmware_version, 'V1.10E', 'firmware string';

# reply error
push @{$t->{replies}}, sub { my $c = unpack 'v', substr($_[0], 2, 2); frame(pack('vC', $c, 0x04)) };
eval { $ev3->battery_level };
like $@, qr/direct command failed/, 'direct reply error dies';

# stale reply with another counter, then the right one
push @{$t->{replies}}, sub {
    my $c = unpack 'v', substr($_[0], 2, 2);
    [frame(pack('vC', ($c + 7) & 0xFFFF, 0x02) . "\x09"), frame(pack('vC', $c, 0x02) . "\x2a")];
};
is $ev3->battery_level, 42, 'stale reply skipped';

# ---- motors ----
$t->{sent} = [];
push @{$t->{replies}}, ok_reply();
$ev3->motor_speed('BC', 50);
is hex_of(substr($t->{sent}[0], 7)), 'a500068132' . 'a60006', 'motor speed + start on B and C';

push @{$t->{replies}}, ok_reply(pack('cx3l<', 12, -720));
is_deeply [$ev3->motor_read('A')], [12, -720], 'motor read';
is hex_of(substr($t->{sent}[-1], 7)), 'a8000060' . '64', 'motor read frame';

eval { $ev3->motor_speed('E', 10) };
like $@, qr/Unknown motor port/, 'bad port';

# ---- sensors ----
my @list = (16, 126, 29, 126, (126) x 12, 7, 8, 126, 126, (126) x 12);
push @{$t->{replies}}, ok_reply(pack('C32c', @list, 0));
my $d = $ev3->devices;
is_deeply [@{$d}{qw(1 2 3 4 A B C D)}], [16, 126, 29, 126, 7, 8, 126, 126], 'device list';

push @{$t->{replies}}, ok_reply(pack 'f<', 37);
is $ev3->sensor_read(3, 0), 37, 'sensor read si';
is hex_of(substr($t->{sent}[-1], 7)), '991d000200000160', 'READY_SI frame for port 3 mode 0';

push @{$t->{replies}}, ok_reply(pack 'f<', 5);
is $ev3->color(3), 'red', 'color name';

# ---- files ----
$t->{sent} = [];
push @{$t->{replies}}, sys_reply(0, "\x07"), sys_reply(8, "\x07");
is $ev3->put_file('../prjs/x.txt', 'hello'), 5, 'put file';
is hex_of(substr($t->{sent}[0], 4)), '0192' . '05000000' . unpack('H*', "../prjs/x.txt\0"), 'begin download frame';
is hex_of(substr($t->{sent}[1], 4)), '019307' . unpack('H*', 'hello'), 'continue download frame';

my $big = 'x' x 2500;
push @{$t->{replies}}, sys_reply(0, pack('VC', 2500, 3) . substr($big, 0, 1000)),
                       sys_reply(0, "\x03" . substr($big, 1000, 1000)),
                       sys_reply(8, "\x03" . substr($big, 2000));
is $ev3->get_file('../prjs/big'), $big, 'get file in 3 chunks';

my $listing = "./\n../\nDemo/\n" . ('A' x 32) . " 0000002A prog.rbf\n";
push @{$t->{replies}}, sys_reply(8, pack('VC', length $listing, 0) . $listing);
is_deeply [$ev3->list_files('../prjs')],
    [{name => 'Demo', dir => 1}, {name => 'prog.rbf', size => 42, md5 => 'a' x 32}], 'list files';
like hex_of($t->{sent}[-1]), qr/0199e803/, 'list files asks 1000 bytes';

push @{$t->{replies}}, sys_reply(6);
eval { $ev3->delete_file('/nope') };
like $@, qr/ILLEGAL_PATH/, 'system error status dies with its name';

# ---- mailboxes ----
$t->{sent} = [];
$ev3->mailbox_send_text('abc', 'hi');
is hex_of(substr($t->{sent}[0], 4)), '819e' . '04' . unpack('H*', "abc\0") . '0300' . unpack('H*', "hi\0"), 'mailbox frame';

# a mailbox message arriving before a reply is queued
push @{$t->{replies}}, sub {
    my $c = unpack 'v', substr($_[0], 2, 2);
    [frame(pack('vCC', 0, 0x81, 0x9E) . "\x04box\0" . pack('v', 4) . pack('f<', 1.5)),
     frame(pack('vC', $c, 0x02) . "\x10")];
};
is $ev3->battery_level, 16, 'reply after a mailbox message';
my ($box, $payload) = $ev3->mailbox_read(0);
is $box, 'box', 'mailbox name';
is LEGO::EV3::mailbox_decode_number($payload), 1.5, 'mailbox number';

# ---- program start uses locals ----
$t->{sent} = [];
push @{$t->{replies}}, ok_reply();
$ev3->run_program('../prjs/Demo/Demo.rbf');
is hex_of(substr($t->{sent}[0], 5, 2)), '0020', '8 bytes of locals';
like hex_of(substr($t->{sent}[0], 7)), qr/^c008820100/, 'load image into slot 1';

# ---- display ----
$t->{sent} = [];
push @{$t->{replies}}, ok_reply();
$ev3->draw(sub { $_[0]->clear->text(1, 10, 20, 'Hi') });
is hex_of(substr($t->{sent}[0], 7)), '8401' . '8405010a14' . unpack('H*', "\x84Hi\0") . '8400', 'draw frame';

done_testing;
