#!/usr/bin/perl

use strict; use warnings;

my $ev3 = LEGO::EV3->new("00:16:53:51:23:FF");

#$ev3->execute_ev3_command(LEGO::EV3::play_tone(2, 1000, 1000));
$ev3->execute_ev3_command(LEGO::EV3::play_tone());

package LEGO::EV3;

use strict; use warnings;

use Errno qw(EINPROGRESS EAGAIN EWOULDBLOCK EINTR);
use IO::Handle;
use Socket qw(SOCK_STREAM SOL_SOCKET SO_ERROR);

our @ISA = qw(Exporter);
our @EXPORT_OK = qw(
    LEGO_EV3_DIRECT_COMMAND_REPLY
    LEGO_EV3_DIRECT_COMMAND_NO_REPLY
);

# bluetooth (linux bluez) socket constants, not exported by Socket.pm
use constant AF_BLUETOOTH             => 31;   # PF_BLUETOOTH
use constant BTPROTO_RFCOMM           => 3;

use constant CONNECT_TIMEOUT          => 10;   # seconds
use constant REPLY_TIMEOUT            => 5;    # seconds

# direct commands
use constant LEGO_EV3_DIRECT_COMMAND_REPLY    => 0x00;
use constant LEGO_EV3_DIRECT_COMMAND_NO_REPLY => 0x80;
use constant LEGO_EV3_DIRECT_COMMAND_DATA8    => 0x81;
use constant LEGO_EV3_DIRECT_COMMAND_DATA16   => 0x82;
use constant LEGO_EV3_OP_SOUND                => 0x94;
use constant LEGO_EV3_OP_SOUND_TONE           => 0x01;

# system commands
use constant LEGO_EV3_SYSTEM_COMMAND_REPLY    => 0x01;
use constant LEGO_EV3_SYSTEM_COMMAND_NO_REPLY => 0x81;
use constant LEGO_EV3_BEGIN_DOWNLOAD          => 0x92;
use constant LEGO_EV3_CONTINUE_DOWNLOAD       => 0x93;
use constant LEGO_EV3_BEGIN_UPLOAD            => 0x94;
use constant LEGO_EV3_CONTINUE_UPLOAD         => 0x95;
use constant LEGO_EV3_BEGIN_GETFILE           => 0x96;
use constant LEGO_EV3_CONTINUE_GETFILE        => 0x97;
use constant LEGO_EV3_CLOSE_FILEHANDLE        => 0x98;
use constant LEGO_EV3_LIST_FILES              => 0x99;
use constant LEGO_EV3_CONTINUE_LIST_FILES     => 0x9A;
use constant LEGO_EV3_CREATE_DIR              => 0x9B;
use constant LEGO_EV3_DELETE_FILE             => 0x9C;
use constant LEGO_EV3_LIST_OPEN_HANDLES       => 0x9D;
use constant LEGO_EV3_WRITEMAILBOX            => 0x9E;
use constant LEGO_EV3_BLUETOOTHPIN            => 0x9F;
use constant LEGO_EV3_ENTERFWUPDATE           => 0xA0;

# system command reply types
use constant LEGO_EV3_SYSTEM_REPLY            => 0x03;
use constant LEGO_EV3_SYSTEM_NO_REPLY         => 0x05;
use constant LEGO_EV3_SUCCESS                 => 0x00;
use constant LEGO_EV3_UNKNOWN_HANDLE          => 0x01;
use constant LEGO_EV3_HANDLE_NOT_READY        => 0x02;
use constant LEGO_EV3_CORRUPT_FILE            => 0x03;
use constant LEGO_EV3_NO_HANDLES_AVAILABLE    => 0x04;
use constant LEGO_EV3_NO_PERMISSION           => 0x05;
use constant LEGO_EV3_ILLEGAL_PATH            => 0x06;
use constant LEGO_EV3_FILE_EXITS              => 0x07;
use constant LEGO_EV3_END_OF_FILE             => 0x08;
use constant LEGO_EV3_SIZE_ERROR              => 0x09;
use constant LEGO_EV3_UNKNOWN_ERROR           => 0x0A;
use constant LEGO_EV3_ILLEGAL_FILENAME        => 0x0B;
use constant LEGO_EV3_ILLEGAL_CONNECTION      => 0x0C;


sub new {
    my ($class, $hwaddr) = @_;
    die "Invalid bluetooth address: $hwaddr\n"
        unless defined $hwaddr and $hwaddr =~ /^(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$/;
    return bless {hwaddr => $hwaddr, channel => 1, _counter => 0}, $class;
}

sub execute_ev3_command {
    my ($self, $msg, $need_reply) = @_;

    return unless length($msg);
    ($msg, $need_reply) = $self->make_ev3_command($msg, $need_reply);
    return unless length($msg);

    # initialize and keep the bluetooth rfcomm connection
    my $fh = $self->init_ev3_comm();

    my $reply = eval {
        # send command
        my $wr = syswrite($fh, $msg);
        die "Error sending command: $!\n"
            if !defined $wr or $wr != length($msg);

        # fetch reply only if we asked for one
        $need_reply ? $self->read_reply($fh) : undef;
    };
    if ($@) {
        # drop the connection so the next command reconnects
        $self->close_ev3_comm();
        die $@;
    }
    return $reply;
}

# RFCOMM reply: 2 byte little endian length, then <length> bytes
sub read_reply {
    my ($self, $fh) = @_;
    my $hdr = $self->read_exact($fh, 2);
    my $len = unpack('v', $hdr);
    return $hdr if $len == 0;
    return $hdr . $self->read_exact($fh, $len);
}

sub read_exact {
    my ($self, $fh, $n) = @_;
    my $buf = '';
    while (length($buf) < $n) {
        my $rin = '';
        vec($rin, fileno($fh), 1) = 1;
        my $rout = $rin;
        my $nfound = select($rout, undef, undef, REPLY_TIMEOUT);
        if ($nfound < 0) {
            next if $! == EINTR;
            die "Error select: $!\n";
        }
        die "Timeout waiting for reply from EV3\n" if $nfound == 0;

        my $got = sysread($fh, my $chunk, $n - length($buf));
        if (!defined $got) {
            next if $! == EAGAIN or $! == EWOULDBLOCK or $! == EINTR;
            die "Error receiving reply: $!\n";
        }
        die "EOF from EV3 while waiting for reply\n" if $got == 0;
        $buf .= $chunk;
    }
    return $buf;
}

sub init_ev3_comm {
    my ($self) = @_;
    return $self->{_bt} if defined $self->{_bt};

    socket(my $sock, AF_BLUETOOTH, SOCK_STREAM, BTPROTO_RFCOMM)
        or die "Error creating rfcomm socket for $self->{hwaddr}: $!\n";
    $sock->autoflush(1);
    $sock->blocking(0);

    # non-blocking connect with a timeout
    my $addr = $self->sockaddr_rc();
    if (!connect($sock, $addr)) {
        die "Error connecting to rfcomm for $self->{hwaddr}: $!\n"
            unless $! == EINPROGRESS or $! == EAGAIN;

        my $win = '';
        vec($win, fileno($sock), 1) = 1;
        my $wout = $win;
        my $nfound = select(undef, $wout, undef, CONNECT_TIMEOUT);
        if ($nfound <= 0) {
            close($sock);
            die "Timeout connecting to rfcomm for $self->{hwaddr}\n" if $nfound == 0;
            die "Error select while connecting: $!\n";
        }

        my $err = unpack('i', getsockopt($sock, SOL_SOCKET, SO_ERROR));
        if ($err) {
            close($sock);
            $! = $err;
            die "Error connecting to rfcomm for $self->{hwaddr}: $!\n";
        }
    }

    $SIG{PIPE} = 'IGNORE';
    $self->{_bt} = $sock;
    return $sock;
}

# struct sockaddr_rc { sa_family_t family; bdaddr_t bdaddr; uint8_t channel; }
# bdaddr_t is stored little endian, i.e. the octets in reverse order
sub sockaddr_rc {
    my ($self) = @_;
    my $bdaddr = scalar reverse pack('H*', join('', split /:/, $self->{hwaddr}));
    return pack('S a6 C x', AF_BLUETOOTH, $bdaddr, $self->{channel} // 1);
}

sub close_ev3_comm {
    my ($self) = @_;
    my $fh = delete $self->{_bt};
    close($fh) if defined $fh;
    return;
}

sub DESTROY {
    my ($self) = @_;
    $self->close_ev3_comm();
}

sub play_tone {
    my ($volume, $frequency, $duration) = @_;
    my $msg = '';
    $msg .= pack('CCC', LEGO_EV3_DIRECT_COMMAND_NO_REPLY, 0, 0);
    $msg .= pack('CC', LEGO_EV3_OP_SOUND, LEGO_EV3_OP_SOUND_TONE);
    $msg .= pack('CCCvCv', LEGO_EV3_DIRECT_COMMAND_DATA8, $volume//2, LEGO_EV3_DIRECT_COMMAND_DATA16, $frequency//1000, LEGO_EV3_DIRECT_COMMAND_DATA16, $duration//100);
    return $msg, 0;
}

sub make_ev3_command {
    my ($self, $cmd, $need_reply) = @_;
    # size, cmd, counter
    my $msg = pack('v', $self->{_counter}++).$cmd;
    $msg = pack('v', length($msg)).$msg;
    return $msg, $need_reply;
}
