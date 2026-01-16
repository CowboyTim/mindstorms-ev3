#!/usr/bin/perl

use strict; use warnings;

my $ev3 = LEGO::EV3->new("00:16:53:51:23:FF");

#$ev3->execute_ev3_command(LEGO::EV3::play_tone(2, 1000, 1000));
$ev3->execute_ev3_command(LEGO::EV3::play_tone());

package LEGO::EV3;

use strict; use warnings;

our @ISA = qw(Exporter);
our @EXPORT_OK = qw(
    LEGO_EV3_DIRECT_COMMAND_REPLY
    LEGO_EV3_DIRECT_COMMAND_NO_REPLY
);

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
    return bless {hwaddr => $hwaddr, channel => 1, _counter => 0}, $class;
}

sub execute_ev3_command {
    my ($self, $msg, $need_reply) = @_;

    return unless length($msg);
    ($msg, $need_reply) = $self->make_ev3_command($msg, $need_reply);
    return unless length($msg);

    # initialize and keep the bluetooth rfcomm connection
    my $fh = $self->init_ev3_comm();

    # send command
    my $wr = syswrite($fh, $msg);
    if(!defined $wr or $wr == 0 or $wr != length($msg)){
        delete $self->{_bt};
        die "Error sending command: $!\n";
    }

    # return if we don't need a reply
    return unless $need_reply;

    # fetch reply if we asked for a reply
    my ($rv, $rin, $rout) = (0, '', '');
    vec($rin, fileno($fh), 1) = 1;
    my $reply_data = '';
    do {{
        select my $rout = $rin, undef, undef, undef
            or (!$!{EINTR} and die "Error select: $!\n");
        $rv = sysread($fh, my $rbuf, 100);
        if(!defined $rv){
            delete $self->{_bt};
            die "Error receiving reply: $!\n";
        }
        if($rv == 0){
            delete $self->{_bt};
            die "EOF: $!\n";
        }
        $reply_data .= $rbuf;
    }} until $rv == 0;

    return $reply_data if length($reply_data);
    return;
}

sub init_ev3_comm {
    my ($self) = @_;
    return $self->{_bt} if defined $self->{_bt};
    eval {require Net::Bluetooth};
    die $@ if $@;
    my $rf_comm = Net::Bluetooth->newsocket("RFCOMM")
        or die "Error creating rfcomm socket for $self->{hwaddr}: $!\n";
    $rf_comm->connect($self->{hwaddr}, $self->{channel}//1) != 0
        and die "Error connecting to rfcomm for $self->{hwaddr}: $!\n";
    my $bt_socket = $rf_comm->perlfh();
    $bt_socket->autoflush(1);
    $bt_socket->blocking(0);
    $SIG{PIPE} = 'IGNORE';
    $self->{_bt} = $bt_socket;
    return $bt_socket;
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
