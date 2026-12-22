package LEGO::EV3::Transport;

# Connections to an EV3 brick. Every transport moves whole EV3 frames:
# a 2 byte little endian length followed by that many bytes.
#
#   LEGO::EV3::Transport::Bluetooth  RFCOMM socket (bluez), channel 1
#   LEGO::EV3::Transport::Serial     a serial device such as /dev/rfcomm0
#   LEGO::EV3::Transport::WiFi       TCP port 5555, after the EV3 unlock
#   LEGO::EV3::Transport::USB        Linux hidraw device of the brick

use strict; use warnings;

use Carp qw(croak);
use Errno qw(EINPROGRESS EAGAIN EWOULDBLOCK EINTR);
use IO::Handle;
use Time::HiRes qw(time);

use constant CONNECT_TIMEOUT => 10;   # seconds
use constant IO_TIMEOUT      => 5;    # seconds

sub fh { return $_[0]{fh} }

sub _wait_fh {
    my ($self, $fh, $write, $timeout) = @_;
    my $deadline = time() + $timeout;
    while (1) {
        my $left = $deadline - time();
        return 0 if $left <= 0;
        my $v = '';
        vec($v, fileno($fh), 1) = 1;
        my $n = $write ? select(undef, $v, undef, $left) : select($v, undef, undef, $left);
        if ($n < 0) {
            next if $! == EINTR;
            die "Error select: $!\n";
        }
        return $n;
    }
}

# write all of $buf, also on a non-blocking handle
sub _write_all {
    my ($self, $fh, $buf) = @_;
    my $off = 0;
    while ($off < length($buf)) {
        my $wr = syswrite($fh, $buf, length($buf) - $off, $off);
        if (!defined $wr) {
            if ($! == EAGAIN or $! == EWOULDBLOCK or $! == EINTR) {
                die "Timeout sending to EV3\n" unless $self->_wait_fh($fh, 1, IO_TIMEOUT);
                next;
            }
            die "Error sending to EV3: $!\n";
        }
        $off += $wr;
    }
    return;
}

sub _read_exact {
    my ($self, $fh, $n, $timeout) = @_;
    my $buf = '';
    while (length($buf) < $n) {
        die "Timeout waiting for reply from EV3\n"
            unless $self->_wait_fh($fh, 0, $timeout // IO_TIMEOUT);
        my $got = sysread($fh, my $chunk, $n - length($buf));
        if (!defined $got) {
            next if $! == EAGAIN or $! == EWOULDBLOCK or $! == EINTR;
            die "Error receiving from EV3: $!\n";
        }
        die "Connection to EV3 closed\n" if $got == 0;
        $buf .= $chunk;
    }
    return $buf;
}

# default for stream transports
sub send_frame {
    my ($self, $frame) = @_;
    $self->_write_all($self->{fh}, $frame);
    return;
}

sub read_frame {
    my ($self, $timeout) = @_;
    my $hdr = $self->_read_exact($self->{fh}, 2, $timeout);
    my $len = unpack 'v', $hdr;
    return $hdr if $len == 0;
    return $hdr . $self->_read_exact($self->{fh}, $len, $timeout);
}

# true when a frame (or part of one) is waiting to be read
sub pending {
    my ($self, $timeout) = @_;
    return $self->_wait_fh($self->{fh}, 0, $timeout // 0) > 0;
}

sub close {
    my ($self) = @_;
    my $fh = delete $self->{fh};
    CORE::close($fh) if defined $fh;
    return;
}

sub DESTROY { $_[0]->close }


package LEGO::EV3::Transport::Bluetooth;

use strict; use warnings;
our @ISA = ('LEGO::EV3::Transport');

use Errno qw(EINPROGRESS EAGAIN);
use Socket qw(SOCK_STREAM SOL_SOCKET SO_ERROR);

# bluetooth (linux bluez) socket constants, not exported by Socket.pm
use constant AF_BLUETOOTH   => 31;
use constant BTPROTO_RFCOMM => 3;
use constant RETRY_TIME     => 20;   # seconds

sub new {
    my ($class, %opt) = @_;
    my $addr = $opt{address};
    die "Invalid bluetooth address: " . ($addr // 'undef') . "\n"
        unless defined $addr and $addr =~ /^(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$/;
    my $self = bless {address => $addr, channel => $opt{channel} // 1}, $class;
    my $timeout = $opt{timeout} // LEGO::EV3::Transport::CONNECT_TIMEOUT;

    # the brick refuses a new connection while the bluetooth link of the last
    # one is still up (some seconds after it closed). Each attempt keeps that
    # link up, so wait quietly for the link to drop, then try again
    my $deadline = Time::HiRes::time() + ($opt{retry} // RETRY_TIME);
    while (1) {
        last if eval { $self->_connect($timeout); 1 };
        my $err = $@;
        die $err unless $self->{_retryable} and Time::HiRes::time() < $deadline;
        _wait_link_down(5);
    }
    return $self;
}

# wait until no bluetooth link (hciN:handle in sysfs) is up, at most $max
# seconds; with other bluetooth devices connected this waits the full time
sub _wait_link_down {
    my ($max) = @_;
    my $end = Time::HiRes::time() + $max;
    select(undef, undef, undef, 0.5);
    while (Time::HiRes::time() < $end) {
        last unless grep { m{/hci\d+:\d+\z} } glob '/sys/class/bluetooth/*';
        select(undef, undef, undef, 0.25);
    }
    return;
}

# struct sockaddr_rc { sa_family_t family; bdaddr_t bdaddr; uint8_t channel; }
# bdaddr_t is stored little endian, i.e. the octets in reverse order
sub sockaddr_rc {
    my ($address, $channel) = @_;
    my $bdaddr = scalar reverse pack('H*', join('', split /:/, $address));
    return pack('S a6 C x', AF_BLUETOOTH, $bdaddr, $channel);
}

sub _connect {
    my ($self, $timeout) = @_;
    $self->{_retryable} = 0;
    my $who = "$self->{address} channel $self->{channel}";
    socket(my $sock, AF_BLUETOOTH, SOCK_STREAM, BTPROTO_RFCOMM)
        or die "Error creating rfcomm socket for $who: $!\n";
    $sock->blocking(0);

    if (!connect($sock, sockaddr_rc($self->{address}, $self->{channel}))) {
        if ($! != EINPROGRESS and $! != EAGAIN) {
            $self->{_retryable} = $!{EBUSY} || $!{ECONNREFUSED} || $!{ECONNRESET};
            my $err = "$!";
            $err .= " (the EV3 is connected to another program, or a connection is still closing)" if $!{EBUSY};
            CORE::close($sock);
            die "Error connecting to rfcomm for $who: $err\n";
        }
        if (!$self->_wait_fh($sock, 1, $timeout)) {
            CORE::close($sock);
            die "Timeout connecting to rfcomm for $who\n";
        }
        my $opt = getsockopt($sock, SOL_SOCKET, SO_ERROR);
        my $err = defined $opt ? unpack('i', $opt) : $! + 0;
        if ($err) {
            CORE::close($sock);
            $! = $err;
            $self->{_retryable} = $!{EBUSY} || $!{ECONNREFUSED} || $!{ECONNRESET};
            die "Error connecting to rfcomm for $who: $!\n";
        }
    }
    $SIG{PIPE} = 'IGNORE';
    $self->{fh} = $sock;
    return;
}


package LEGO::EV3::Transport::Serial;

use strict; use warnings;
our @ISA = ('LEGO::EV3::Transport');

use Fcntl qw(O_RDWR O_NOCTTY O_NONBLOCK);
use POSIX qw(:termios_h);

sub new {
    my ($class, %opt) = @_;
    my $dev = $opt{device} // '/dev/rfcomm0';
    sysopen(my $fh, $dev, O_RDWR | O_NOCTTY | O_NONBLOCK)
        or die "Error opening $dev: $!\n";

    # raw mode: no echo, no line editing, no character translation
    my $t = POSIX::Termios->new;
    if ($t->getattr(fileno $fh)) {
        $t->setlflag($t->getlflag & ~(ECHO | ECHONL | ICANON | ISIG | IEXTEN));
        $t->setiflag($t->getiflag & ~(IGNBRK | BRKINT | PARMRK | ISTRIP | INLCR | IGNCR | ICRNL | IXON));
        $t->setoflag($t->getoflag & ~OPOST);
        $t->setcflag(($t->getcflag & ~(CSIZE | PARENB)) | CS8 | CREAD | CLOCAL);
        $t->setcc(VMIN, 1);
        $t->setcc(VTIME, 0);
        $t->setattr(fileno $fh, TCSANOW) or die "Error setting raw mode on $dev: $!\n";
    }
    return bless {device => $dev, fh => $fh}, $class;
}


package LEGO::EV3::Transport::WiFi;

use strict; use warnings;
our @ISA = ('LEGO::EV3::Transport');

use IO::Socket::INET;

use constant BEACON_PORT => 3015;
use constant EV3_PORT    => 5555;

# wait for the UDP beacon the EV3 sends every few seconds:
# returns {host, port, serial, name}
sub discover {
    my ($class, %opt) = @_;
    my $timeout = $opt{timeout} // 15;
    my $udp = IO::Socket::INET->new(Proto => 'udp', LocalPort => BEACON_PORT, ReuseAddr => 1)
        or die "Error listening for EV3 beacon on udp port " . BEACON_PORT . ": $!\n";
    my $deadline = time + $timeout;
    while (time < $deadline) {
        my $v = '';
        vec($v, fileno($udp), 1) = 1;
        next unless select($v, undef, undef, 1) > 0;
        my $from = $udp->recv(my $msg, 1024) or next;
        my %h = $msg =~ /^([\w-]+):\s*(.*?)\r?$/mg;
        next unless ($h{Protocol} // '') eq 'EV3';
        my ($port, $iaddr) = Socket::sockaddr_in($from);
        my $host = Socket::inet_ntoa($iaddr);
        next if defined $opt{serial} and lc($h{'Serial-Number'} // '') ne lc $opt{serial};
        # answering the beacon makes the brick accept the TCP connection
        $udp->send("\0", 0, $from);
        return {host => $host, udp_port => $port, port => $h{Port} // EV3_PORT,
                serial => $h{'Serial-Number'}, name => $h{Name}};
    }
    die "No EV3 found on the network within ${timeout}s\n";
}

sub new {
    my ($class, %opt) = @_;
    my ($host, $port, $serial) = @opt{qw(host port serial)};
    if (!defined $host or !defined $serial) {
        my $b = $class->discover(%opt);
        $host //= $b->{host};
        $port //= $b->{port};
        $serial //= $b->{serial};
    }
    $port //= EV3_PORT;
    my $sock = IO::Socket::INET->new(PeerAddr => $host, PeerPort => $port, Proto => 'tcp',
                                     Timeout => $opt{timeout} // LEGO::EV3::Transport::CONNECT_TIMEOUT)
        or die "Error connecting to EV3 at $host:$port: $@\n";
    $sock->autoflush(1);
    my $self = bless {host => $host, port => $port, serial => $serial, fh => $sock}, $class;

    # unlock the brick for EV3 commands
    $self->_write_all($sock, "GET /target?sn=$serial VMTP1.0\r\nProtocol: EV3\r\n\r\n");
    my $resp = '';
    while ($resp !~ /\r\n\r\n/) {
        $resp .= $self->_read_exact($sock, 1);
        die "Unexpected unlock reply from EV3: $resp\n" if length($resp) > 256;
    }
    die "EV3 refused the connection: $resp\n" unless $resp =~ /^Accept:\s*EV340/;
    return $self;
}


package LEGO::EV3::Transport::USB;

use strict; use warnings;
our @ISA = ('LEGO::EV3::Transport');

use Fcntl qw(O_RDWR O_NONBLOCK);

use constant VENDOR_ID   => 0x0694;
use constant PRODUCT_ID  => 0x0005;
use constant REPORT_SIZE => 1024;

# the hidraw device nodes of connected EV3 bricks
sub find_devices {
    my @found;
    for my $dir (glob '/sys/class/hidraw/hidraw*') {
        open(my $fh, '<', "$dir/device/uevent") or next;
        local $/;
        my $ue = <$fh>;
        if ($ue =~ /^HID_ID=\w+:0*(\w+):0*(\w+)$/m
                and hex($1) == VENDOR_ID and hex($2) == PRODUCT_ID) {
            (my $name = $dir) =~ s{.*/}{};
            push @found, "/dev/$name";
        }
    }
    return @found;
}

sub new {
    my ($class, %opt) = @_;
    my $dev = $opt{device} // (find_devices())[0]
        // die "No EV3 found on USB\n";
    sysopen(my $fh, $dev, O_RDWR | O_NONBLOCK)
        or die "Error opening $dev: $!\n";
    return bless {device => $dev, fh => $fh}, $class;
}

# one output report: report id 0, then the frame padded to the report size
sub send_frame {
    my ($self, $frame) = @_;
    die "Frame too large for USB: " . length($frame) . " bytes\n" if length($frame) > REPORT_SIZE;
    $self->_write_all($self->{fh}, "\0" . $frame . ("\0" x (REPORT_SIZE - length $frame)));
    return;
}

# every input report holds one frame at its start
sub read_frame {
    my ($self, $timeout) = @_;
    while (1) {
        die "Timeout waiting for reply from EV3\n"
            unless $self->_wait_fh($self->{fh}, 0, $timeout // LEGO::EV3::Transport::IO_TIMEOUT);
        my $got = sysread($self->{fh}, my $report, REPORT_SIZE + 1);
        if (!defined $got) {
            next if $!{EAGAIN} or $!{EWOULDBLOCK} or $!{EINTR};
            die "Error receiving from EV3: $!\n";
        }
        die "USB connection to EV3 closed\n" if $got == 0;
        next if $got < 2;
        my $len = unpack 'v', $report;
        die "Short USB report from EV3\n" if $len + 2 > $got;
        return substr($report, 0, $len + 2);
    }
}

1;
