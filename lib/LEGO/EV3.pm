package LEGO::EV3;

# LEGO Mindstorms EV3 brick over Bluetooth, Wi-Fi, USB or a serial device,
# speaking the EV3 communication protocol (direct and system commands)
# of the standard LEGO firmware.

use strict; use warnings;

use Carp qw(croak);
use Exporter qw(import);
use LEGO::EV3::Command qw(:all);
use LEGO::EV3::Transport;
use Time::HiRes qw(time);

our $VERSION = '0.10';

# ---- protocol --------------------------------------------------------------

use constant {
    DIRECT_COMMAND_REPLY    => 0x00,
    DIRECT_COMMAND_NO_REPLY => 0x80,
    SYSTEM_COMMAND_REPLY    => 0x01,
    SYSTEM_COMMAND_NO_REPLY => 0x81,
    DIRECT_REPLY            => 0x02,
    DIRECT_REPLY_ERROR      => 0x04,
    SYSTEM_REPLY            => 0x03,
    SYSTEM_REPLY_ERROR      => 0x05,
    MAX_FRAME               => 1024,
    CHUNK                   => 1000,   # file transfer bytes per frame
};

# system commands
use constant {
    BEGIN_DOWNLOAD      => 0x92,
    CONTINUE_DOWNLOAD   => 0x93,
    BEGIN_UPLOAD        => 0x94,
    CONTINUE_UPLOAD     => 0x95,
    BEGIN_GETFILE       => 0x96,
    CONTINUE_GETFILE    => 0x97,
    CLOSE_FILEHANDLE    => 0x98,
    LIST_FILES          => 0x99,
    CONTINUE_LIST_FILES => 0x9A,
    CREATE_DIR          => 0x9B,
    DELETE_FILE         => 0x9C,
    LIST_OPEN_HANDLES   => 0x9D,
    WRITEMAILBOX        => 0x9E,
    BLUETOOTHPIN        => 0x9F,
    ENTERFWUPDATE       => 0xA0,
};

# system command status
use constant {
    SUCCESS             => 0x00,
    UNKNOWN_HANDLE      => 0x01,
    HANDLE_NOT_READY    => 0x02,
    CORRUPT_FILE        => 0x03,
    NO_HANDLES_AVAILABLE=> 0x04,
    NO_PERMISSION       => 0x05,
    ILLEGAL_PATH        => 0x06,
    FILE_EXITS          => 0x07,
    END_OF_FILE         => 0x08,
    SIZE_ERROR          => 0x09,
    UNKNOWN_ERROR       => 0x0A,
    ILLEGAL_FILENAME    => 0x0B,
    ILLEGAL_CONNECTION  => 0x0C,
};
our @STATUS_NAMES = qw(SUCCESS UNKNOWN_HANDLE HANDLE_NOT_READY CORRUPT_FILE
    NO_HANDLES_AVAILABLE NO_PERMISSION ILLEGAL_PATH FILE_EXISTS END_OF_FILE
    SIZE_ERROR UNKNOWN_ERROR ILLEGAL_FILENAME ILLEGAL_CONNECTION);

# opcodes (lms2012 bytecodes.h)
use constant {
    opPROGRAM_STOP      => 0x02,
    opPROGRAM_START     => 0x03,
    opPROGRAM_INFO      => 0x0C,
    opMEMORY_READ       => 0x7F,
    opINFO              => 0x7C,
    opSTRINGS           => 0x7D,
    opUI_FLUSH          => 0x80,
    opUI_READ           => 0x81,
    opUI_WRITE          => 0x82,
    opUI_BUTTON         => 0x83,
    opUI_DRAW           => 0x84,
    opKEEP_ALIVE        => 0x90,
    opSOUND             => 0x94,
    opSOUND_TEST        => 0x95,
    opSOUND_READY       => 0x96,
    opINPUT_DEVICE_LIST => 0x98,
    opINPUT_DEVICE      => 0x99,
    opINPUT_READ        => 0x9A,
    opINPUT_TEST        => 0x9B,
    opINPUT_READY       => 0x9C,
    opINPUT_READSI      => 0x9D,
    opINPUT_READEXT     => 0x9E,
    opINPUT_WRITE       => 0x9F,
    opOUTPUT_GET_TYPE   => 0xA0,
    opOUTPUT_SET_TYPE   => 0xA1,
    opOUTPUT_RESET      => 0xA2,
    opOUTPUT_STOP       => 0xA3,
    opOUTPUT_POWER      => 0xA4,
    opOUTPUT_SPEED      => 0xA5,
    opOUTPUT_START      => 0xA6,
    opOUTPUT_POLARITY   => 0xA7,
    opOUTPUT_READ       => 0xA8,
    opOUTPUT_TEST       => 0xA9,
    opOUTPUT_READY      => 0xAA,
    opOUTPUT_POSITION   => 0xAB,
    opOUTPUT_STEP_POWER => 0xAC,
    opOUTPUT_TIME_POWER => 0xAD,
    opOUTPUT_STEP_SPEED => 0xAE,
    opOUTPUT_TIME_SPEED => 0xAF,
    opOUTPUT_STEP_SYNC  => 0xB0,
    opOUTPUT_TIME_SYNC  => 0xB1,
    opOUTPUT_CLR_COUNT  => 0xB2,
    opOUTPUT_GET_COUNT  => 0xB3,
    opOUTPUT_PRG_STOP   => 0xB4,
    opSYSTEM            => 0x60,
    opFILE              => 0xC0,
    opMEMORY_USAGE      => 0xC5,
    opCOM_GET           => 0xD3,
    opCOM_SET           => 0xD4,
};

# sub commands
use constant {
    # opSOUND
    SOUND_BREAK => 0, SOUND_TONE => 1, SOUND_PLAY => 2, SOUND_REPEAT => 3,
    # opUI_READ
    GET_VBATT => 1, GET_IBATT => 2, GET_OS_VERS => 3, GET_TBATT => 5, GET_IMOTOR => 7,
    GET_HW_VERS => 9, GET_FW_VERS => 10, GET_FW_BUILD => 11, GET_OS_BUILD => 12,
    GET_LBATT => 18, GET_SDCARD => 30, GET_USBSTICK => 31,
    # opUI_WRITE
    UI_LED => 27,
    # opUI_BUTTON
    BTN_SHORTPRESS => 1, BTN_LONGPRESS => 2, BTN_FLUSH => 4, BTN_PRESS => 5,
    BTN_RELEASE => 6, BTN_PRESSED => 9,
    # opUI_DRAW
    DRAW_UPDATE => 0, DRAW_CLEAN => 1, DRAW_PIXEL => 2, DRAW_LINE => 3, DRAW_CIRCLE => 4,
    DRAW_TEXT => 5, DRAW_FILLRECT => 9, DRAW_RECT => 10, DRAW_INVERSERECT => 16,
    DRAW_SELECT_FONT => 17, DRAW_TOPLINE => 18, DRAW_FILLWINDOW => 19, DRAW_DOTLINE => 21,
    DRAW_FILLCIRCLE => 24, DRAW_STORE => 25, DRAW_RESTORE => 26, DRAW_BMPFILE => 28,
    # opINPUT_DEVICE
    IN_GET_FORMAT => 2, IN_GET_TYPEMODE => 5, IN_GET_SYMBOL => 6, IN_CLR_ALL => 10,
    IN_GET_CONNECTION => 12, IN_STOP_ALL => 13, IN_GET_NAME => 21, IN_GET_MODENAME => 22,
    IN_GET_FIGURES => 24, IN_GET_CHANGES => 25, IN_CLR_CHANGES => 26, IN_READY_PCT => 27,
    IN_READY_RAW => 28, IN_READY_SI => 29, IN_GET_MINMAX => 30, IN_GET_BUMPS => 31,
    # opINFO
    INFO_GET_VOLUME => 4, INFO_SET_VOLUME => 5, INFO_GET_MINUTES => 6, INFO_SET_MINUTES => 7,
    # opCOM_GET / opCOM_SET
    COM_GET_ON_OFF => 1, COM_GET_VISIBLE => 2, COM_GET_ID => 12, COM_GET_BRICKNAME => 13,
    COM_SET_ON_OFF => 1, COM_SET_VISIBLE => 2, COM_SET_BRICKNAME => 8,
    # opFILE
    FILE_LOAD_IMAGE => 8,
    # opPROGRAM_INFO
    PRG_GET_STATUS => 22,
};

use constant USER_SLOT => 1;

# hardware for COM_GET/COM_SET on/off
our %HARDWARE = (usb => 1, bluetooth => 2, wifi => 3);

our %LED = (off => 0, green => 1, red => 2, orange => 3,
            green_flash => 4, red_flash => 5, orange_flash => 6,
            green_pulse => 7, red_pulse => 8, orange_pulse => 9);

our %BUTTON = (none => 0, up => 1, enter => 2, down => 3, right => 4, left => 5, back => 6, any => 7);

our %PROGRAM_STATUS = (0x10 => 'running', 0x20 => 'waiting', 0x40 => 'stopped', 0x80 => 'halted');

# device types (lms2012 typedata)
our %DEVICE_TYPES = (
    1 => 'NXT touch', 2 => 'NXT light', 3 => 'NXT sound', 4 => 'NXT color',
    5 => 'NXT ultrasonic', 6 => 'NXT temperature', 7 => 'large motor', 8 => 'medium motor',
    16 => 'EV3 touch', 29 => 'EV3 color', 30 => 'EV3 ultrasonic', 32 => 'EV3 gyro',
    33 => 'EV3 infrared', 99 => 'energy meter', 100 => 'I2C', 124 => 'terminal',
    125 => 'unknown', 126 => 'none', 127 => 'port error',
);
use constant {TYPE_NONE => 126, TYPE_ERROR => 127};

# connection types reported by INPUT_DEVICE GET_CONNECTION
our %CONNECTION = (111 => 'unknown', 117 => 'daisychain', 118 => 'nxt color', 119 => 'nxt dumb',
                   120 => 'nxt iic', 121 => 'input dumb', 122 => 'input uart', 123 => 'output dumb',
                   124 => 'output intelligent', 125 => 'output tacho', 126 => 'none', 127 => 'error');

# sensor modes of the EV3 and NXT sensors, by type
our %MODES = (
    16 => {touch => 0, bump => 1},
    29 => {reflect => 0, ambient => 1, color => 2, ref_raw => 3, rgb_raw => 4, calibrate => 5},
    30 => {cm => 0, inch => 1, listen => 2, si_cm => 3, si_inch => 4, dc_cm => 5, dc_inch => 6},
    32 => {angle => 0, rate => 1, fast => 2, angle_rate => 3, calibrate => 4},
    33 => {proximity => 0, seek => 1, remote => 2, remote_a => 3, s_alt => 4, calibrate => 5},
    7  => {degrees => 0, rotations => 1, power => 2},
    8  => {degrees => 0, rotations => 1, power => 2},
);

our @COLORS = qw(none black blue green yellow red white brown);

our @EXPORT_OK = qw(%LED %BUTTON %DEVICE_TYPES %MODES @COLORS);

# ---- connection ------------------------------------------------------------

# LEGO::EV3->new($bluetooth_address)
# LEGO::EV3->new(bluetooth => $address, channel => 1)
# LEGO::EV3->new(wifi => 1, host => $ip, serial => $serial)
# LEGO::EV3->new(usb => 1, device => '/dev/hidraw0')
# LEGO::EV3->new(serial => '/dev/rfcomm0')
# LEGO::EV3->new(transport => $object)
# option layer => 0..3 selects a daisy chained brick
sub new {
    my $class = shift;
    my %opt = @_ == 1 ? (bluetooth => $_[0]) : @_;
    $opt{bluetooth} //= delete $opt{address} if exists $opt{address};
    croak "Give one of bluetooth, wifi, usb, serial or transport"
        unless grep { defined $opt{$_} } qw(bluetooth wifi usb serial transport);
    my $self = bless {%opt, layer => $opt{layer} // 0, _counter => 0, _mailbox => []}, $class;
    $self->{transport_given} = defined $opt{transport};
    $self->{_transport} = delete $self->{transport};
    return $self;
}

sub transport {
    my ($self) = @_;
    return $self->{_transport} //= do {
        my %o = %$self;
        my $T = 'LEGO::EV3::Transport';
        defined $o{bluetooth} ? "${T}::Bluetooth"->new(address => $o{bluetooth}, channel => $o{channel}, timeout => $o{timeout}, retry => $o{retry})
      : defined $o{serial}    ? "${T}::Serial"->new(device => $o{serial})
      : defined $o{usb}       ? "${T}::USB"->new(device => ($o{usb} =~ m{^/} ? $o{usb} : $o{device}))
      :                         "${T}::WiFi"->new(host => $o{host}, port => $o{port}, serial => $o{serial_number}, timeout => $o{timeout});
    };
}

sub disconnect {
    my ($self) = @_;
    my $t = delete $self->{_transport};
    $t->close if $t and !$self->{transport_given};
    return;
}

sub DESTROY { $_[0]->disconnect }

sub _next_counter {
    my ($self) = @_;
    my $c = $self->{_counter};
    $self->{_counter} = ($c + 1) & 0xFFFF;
    return $c;
}

# send a frame, run $code, and drop the connection when anything fails,
# so that the next command reconnects
sub _guard {
    my ($self, $code) = @_;
    my @r = eval { $code->() };
    if (my $err = $@) {
        $self->disconnect unless $self->{transport_given};
        die $err;
    }
    return wantarray ? @r : $r[0];
}

sub _send {
    my ($self, $type, $body) = @_;
    my $counter = $self->_next_counter;
    my $msg = pack('vC', $counter, $type) . $body;
    croak "Command too large: " . (length($msg) + 2) . " bytes" if length($msg) + 2 > MAX_FRAME;
    $self->transport->send_frame(pack('v', length $msg) . $msg);
    return $counter;
}

# an unsolicited WRITEMAILBOX from the brick: queue it for read_mailbox
sub _take_mailbox {
    my ($self, $frame) = @_;
    return 0 unless length($frame) >= 6;
    my (undef, undef, $type, $cmd) = unpack 'vvCC', $frame;
    return 0 unless $type == SYSTEM_COMMAND_NO_REPLY || $type == SYSTEM_COMMAND_REPLY;
    return 0 unless $cmd == WRITEMAILBOX;
    my $nlen = unpack 'C', substr($frame, 6, 1);
    my $name = substr($frame, 7, $nlen);
    $name =~ s/\0.*\z//s;
    my $plen = unpack 'v', substr($frame, 7 + $nlen, 2);
    push @{$self->{_mailbox}}, [$name, substr($frame, 9 + $nlen, $plen)];
    return 1;
}

# read frames until the reply to $counter; returns (type, body after type)
sub _reply {
    my ($self, $counter, $timeout) = @_;
    while (1) {
        my $frame = $self->transport->read_frame($timeout);
        next if $self->_take_mailbox($frame);
        die "Short reply from EV3\n" if length($frame) < 5;
        my (undef, $c, $type) = unpack 'vvC', $frame;
        next if $c != $counter;   # stale reply of an earlier command
        return ($type, substr($frame, 5));
    }
}

# ---- direct and system commands ---------------------------------------------

sub command { return LEGO::EV3::Command->new }

# run a LEGO::EV3::Command; returns the decoded reply values, in the order
# they were reserved. A reply is waited for when the command reserved reply
# values, or with reply => 1.
sub direct {
    my ($self, $cmd, %opt) = @_;
    my $want = $opt{reply} // $cmd->has_reply;
    my ($type, $data) = $self->_exchange($want ? DIRECT_COMMAND_REPLY : DIRECT_COMMAND_NO_REPLY,
                                         $cmd->header_alloc . $cmd->code, $want, $opt{timeout});
    return unless $want;
    # errors the brick reports leave the connection usable
    die "EV3 direct command failed\n" if $type == DIRECT_REPLY_ERROR;
    die sprintf("Unexpected EV3 reply type 0x%02X\n", $type) if $type != DIRECT_REPLY;
    my @v = $cmd->decode($data);
    return wantarray ? @v : $v[0];
}

# run a system command; returns (status, data) of the reply. Dies on an
# error status, except the ones listed in ok => [...]
sub system_command {
    my ($self, $sys, $payload, %opt) = @_;
    my $want = $opt{reply} // 1;
    my ($type, $data) = $self->_exchange($want ? SYSTEM_COMMAND_REPLY : SYSTEM_COMMAND_NO_REPLY,
                                         pack('C', $sys) . ($payload // ''), $want, $opt{timeout});
    return unless $want;
    die sprintf("Unexpected EV3 reply type 0x%02X\n", $type)
        unless $type == SYSTEM_REPLY or $type == SYSTEM_REPLY_ERROR;
    my ($echo, $status) = unpack 'CC', $data;
    $data = substr($data, 2);
    my %ok = map { $_ => 1 } SUCCESS, @{$opt{ok} // []};
    if (!$ok{$status}) {
        my $name = $STATUS_NAMES[$status] // sprintf('0x%02X', $status);
        die sprintf("EV3 system command 0x%02X failed: %s\n", $sys, $name);
    }
    return ($status, $data);
}

# send one command and, if wanted, wait for its reply: (type, body)
sub _exchange {
    my ($self, $type, $body, $want, $timeout) = @_;
    return $self->_guard(sub {
        my $counter = $self->_send($type, $body);
        return unless $want;
        return $self->_reply($counter, $timeout);
    });
}

# run a single opcode and return its reply values
sub _op {
    my ($self, $build) = @_;
    my $c = $self->command;
    $build->($c);
    return $self->direct($c);
}

# checks the brick answers. Not an empty command: the brick replies to that
# with an error, and its bluetooth stopped answering after one.
sub ping {
    my ($self) = @_;
    $self->battery_level;
    return 1;
}

# ---- sound -----------------------------------------------------------------

sub play_tone {
    my ($self, $volume, $frequency, $duration, %opt) = @_;
    my $c = $self->command->op(opSOUND, SOUND_TONE, $volume // 2, $frequency // 1000, $duration // 100);
    $c->op(opSOUND_READY) if $opt{wait};
    return $self->direct($c, reply => $opt{wait}, timeout => ($duration // 100) / 1000 + 5);
}

sub _sound_name { (my $n = shift) =~ s/\.rsf\z//; return $n }

# play a sound file (.rsf) on the brick, e.g. ./ui/DownloadSucces
sub play_sound {
    my ($self, $file, $volume, %opt) = @_;
    my $c = $self->command->op(opSOUND, $opt{repeat} ? SOUND_REPEAT : SOUND_PLAY,
                               $volume // 50, LCS(_sound_name($file)));
    $c->op(opSOUND_READY) if $opt{wait};
    return $self->direct($c, reply => $opt{wait}, timeout => 60);
}

sub stop_sound { my ($self) = @_; return $self->direct($self->command->op(opSOUND, SOUND_BREAK)) }

sub sound_busy {
    my ($self) = @_;
    return $self->_op(sub { $_[0]->op(opSOUND_TEST, $_[0]->reply('int8')) });
}

sub volume {
    my ($self) = @_;
    return $self->_op(sub { $_[0]->op(opINFO, INFO_GET_VOLUME, $_[0]->reply('int8')) });
}

sub set_volume {
    my ($self, $v) = @_;
    return $self->direct($self->command->op(opINFO, INFO_SET_VOLUME, $v), reply => 1);
}

# ---- brick information -----------------------------------------------------

sub _ui_string {
    my ($self, $sub, $len) = @_;
    $len //= 32;
    return $self->_op(sub { $_[0]->op(opUI_READ, $sub, $len, $_[0]->reply_string($len)) });
}

sub _ui_float {
    my ($self, $sub) = @_;
    return $self->_op(sub { $_[0]->op(opUI_READ, $sub, $_[0]->reply('float')) });
}

sub firmware_version { $_[0]->_ui_string(GET_FW_VERS) }
sub firmware_build   { $_[0]->_ui_string(GET_FW_BUILD) }
sub hardware_version { $_[0]->_ui_string(GET_HW_VERS) }
sub os_version       { $_[0]->_ui_string(GET_OS_VERS) }
sub os_build         { $_[0]->_ui_string(GET_OS_BUILD) }
sub battery_voltage  { $_[0]->_ui_float(GET_VBATT) }    # volt
sub battery_current  { $_[0]->_ui_float(GET_IBATT) }    # ampere
sub battery_temperature_rise { $_[0]->_ui_float(GET_TBATT) }   # degrees C
sub motor_current    { $_[0]->_ui_float(GET_IMOTOR) }   # ampere

sub battery_level {    # percent
    my ($self) = @_;
    return $self->_op(sub { $_[0]->op(opUI_READ, GET_LBATT, $_[0]->reply('int8')) });
}

# (present, total KB, free KB)
sub _storage {
    my ($self, $sub) = @_;
    return $self->_op(sub {
        my $c = shift;
        $c->op(opUI_READ, $sub, $c->reply('int8'), $c->reply('int32'), $c->reply('int32'));
    });
}
sub sdcard   { $_[0]->_storage(GET_SDCARD) }
sub usbstick { $_[0]->_storage(GET_USBSTICK) }

# (total KB, free KB) of the brick's RAM disk
sub memory_usage {
    my ($self) = @_;
    return $self->_op(sub { my $c = shift; $c->op(opMEMORY_USAGE, $c->reply('int32'), $c->reply('int32')) });
}

sub brick_name {
    my ($self) = @_;
    return $self->_op(sub { $_[0]->op(opCOM_GET, COM_GET_BRICKNAME, 30, $_[0]->reply_string(30)) });
}

sub set_brick_name {
    my ($self, $name) = @_;
    croak "Brick name must be 1..12 characters" unless length($name) >= 1 and length($name) <= 12;
    return $self->direct($self->command->op(opCOM_SET, COM_SET_BRICKNAME, LCS($name)), reply => 1);
}

# the brick's own address on usb, bluetooth or wifi (bluetooth: hex without colons)
sub hardware_id {
    my ($self, $hw) = @_;
    my $h = $HARDWARE{$hw // 'bluetooth'} // croak "Unknown hardware: $hw";
    return $self->_op(sub { $_[0]->op(opCOM_GET, COM_GET_ID, $h, 30, $_[0]->reply_string(30)) });
}

sub radio_on {
    my ($self, $hw) = @_;
    my $h = $HARDWARE{$hw} // croak "Unknown hardware: $hw";
    return $self->_op(sub { $_[0]->op(opCOM_GET, COM_GET_ON_OFF, $h, $_[0]->reply('int8')) });
}

sub set_radio_on {
    my ($self, $hw, $on) = @_;
    my $h = $HARDWARE{$hw} // croak "Unknown hardware: $hw";
    return $self->direct($self->command->op(opCOM_SET, COM_SET_ON_OFF, $h, $on ? 1 : 0), reply => 1);
}

sub bluetooth_visible {
    my ($self) = @_;
    return $self->_op(sub { $_[0]->op(opCOM_GET, COM_GET_VISIBLE, $HARDWARE{bluetooth}, $_[0]->reply('int8')) });
}

sub set_bluetooth_visible {
    my ($self, $on) = @_;
    return $self->direct($self->command->op(opCOM_SET, COM_SET_VISIBLE, $HARDWARE{bluetooth}, $on ? 1 : 0), reply => 1);
}

# minutes of inactivity before the brick switches off (0 = never)
sub sleep_minutes {
    my ($self) = @_;
    return $self->_op(sub { $_[0]->op(opINFO, INFO_GET_MINUTES, $_[0]->reply('int8')) });
}

sub set_sleep_minutes {
    my ($self, $m) = @_;
    return $self->direct($self->command->op(opINFO, INFO_SET_MINUTES, $m), reply => 1);
}

# reset the sleep timer
sub keep_alive {
    my ($self, $minutes) = @_;
    return $self->direct($self->command->op(opKEEP_ALIVE, $minutes // 10), reply => 1);
}

sub info {
    my ($self) = @_;
    my %i;
    @i{qw(name firmware firmware_build hardware os)} = (
        $self->brick_name, $self->firmware_version, $self->firmware_build,
        $self->hardware_version, $self->os_version);
    $i{battery_voltage} = $self->battery_voltage;
    $i{battery_current} = $self->battery_current;
    $i{battery_level}   = $self->battery_level;
    @i{qw(memory_total memory_free)} = $self->memory_usage;
    @i{qw(sdcard sdcard_total sdcard_free)} = $self->sdcard;
    $i{volume} = $self->volume;
    $i{sleep_minutes} = $self->sleep_minutes;
    return \%i;
}

# ---- LED, buttons ----------------------------------------------------------

sub set_led {
    my ($self, $pattern) = @_;
    my $p = $pattern =~ /^\d+$/ ? $pattern : $LED{$pattern} // croak "Unknown LED pattern: $pattern";
    return $self->direct($self->command->op(opUI_WRITE, UI_LED, $p), reply => 1);
}

sub _button { my $b = shift; return $b =~ /^\d+$/ ? $b : $BUTTON{$b} // croak "Unknown button: $b" }

sub button_pressed {
    my ($self, $button) = @_;
    my $b = _button($button // 'any');
    return $self->_op(sub { $_[0]->op(opUI_BUTTON, BTN_PRESSED, $b, $_[0]->reply('int8')) });
}

# true once after the button was pressed and released
sub button_short_press {
    my ($self, $button) = @_;
    my $b = _button($button // 'any');
    return $self->_op(sub { $_[0]->op(opUI_BUTTON, BTN_SHORTPRESS, $b, $_[0]->reply('int8')) });
}

sub button_long_press {
    my ($self, $button) = @_;
    my $b = _button($button // 'any');
    return $self->_op(sub { $_[0]->op(opUI_BUTTON, BTN_LONGPRESS, $b, $_[0]->reply('int8')) });
}

# names of the buttons held down now
sub buttons {
    my ($self) = @_;
    my $c = $self->command;
    my @names = grep { $_ ne 'none' and $_ ne 'any' } sort { $BUTTON{$a} <=> $BUTTON{$b} } keys %BUTTON;
    $c->op(opUI_BUTTON, BTN_PRESSED, $BUTTON{$_}, $c->reply('int8')) for @names;
    my @s = $self->direct($c);
    return map { $s[$_] ? $names[$_] : () } 0 .. $#names;
}

sub button_flush { my ($self) = @_; return $self->direct($self->command->op(opUI_BUTTON, BTN_FLUSH), reply => 1) }

# simulate a button press on the brick
sub press_button {
    my ($self, $button) = @_;
    my $b = _button($button);
    my $c = $self->command->op(opUI_BUTTON, BTN_PRESS, $b);
    return $self->direct($c, reply => 1);
}

# what the screen shows, as rows of 0 (white) and 1 (black): 128 rows of
# 178. Copies the framebuffer to /tmp on the brick with a shell command,
# reads it and deletes it. The display chip packs 3 pixels in a byte.
sub screen {
    my ($self) = @_;
    my $tmp = '/tmp/lego-ev3-screen.bin';
    my $shell = sub {
        my $c = $self->command;
        $c->op(opSYSTEM, LCS(shift), $c->reply('int32'));
        $self->direct($c);
    };
    $shell->("cat /dev/fb0 > $tmp");
    my $fb = eval { $self->get_file($tmp) };
    my $error = $@;
    $shell->("rm -f $tmp");
    die $error unless defined $fb;
    my ($w, $h) = (178, 128);
    my $stride = int(length($fb) / $h) or die "Unexpected screen data\n";
    my @rows;
    for my $y (0 .. $h - 1) {
        push @rows, [map {
            my $byte = ord substr($fb, $y * $stride + int($_ / 3), 1);
            my $p = $_ % 3;
            (($byte >> ($p == 0 ? 5 : $p == 1 ? 2 : 0)) & ($p == 2 ? 3 : 7)) ? 1 : 0;
        } 0 .. $w - 1];
    }
    return \@rows;
}

# ---- display (178 x 128 pixels; color 1 = black, 0 = white) ----------------

# $ev3->draw(sub { my $d = shift; $d->clear->text(1, 10, 10, "hello") })
# builds one direct command from the drawing calls and updates the screen
sub draw {
    my ($self, $build, %opt) = @_;
    my $d = LEGO::EV3::Display->new($self->command);
    $build->($d);
    $d->{c}->op(opUI_DRAW, DRAW_UPDATE) unless $opt{no_update};
    return $self->direct($d->{c}, reply => 1);
}

sub display_text {
    my ($self, @lines) = @_;
    return $self->draw(sub {
        my $d = shift;
        $d->clear->topline(0)->font(1);
        my $y = 2;
        for my $l (@lines) { $d->text(1, 2, $y, $l); $y += 16 }
    });
}

sub display_clear { my ($self) = @_; return $self->draw(sub { $_[0]->clear }) }

# ---- motors ----------------------------------------------------------------
# ports: 'A', 'BC', 'ABCD' or a bit mask; speed and power -100..100

sub _ports {
    my ($p) = @_;
    return $p if $p =~ /^\d+$/;
    my $mask = 0;
    for my $l (split //, uc $p) {
        croak "Unknown motor port: $l" unless $l =~ /^[A-D]$/;
        $mask |= 1 << (ord($l) - ord('A'));
    }
    croak "No motor port given" unless $mask;
    return $mask;
}

sub _port_no {
    my ($p) = @_;
    return $p if $p =~ /^[0-3]$/;
    croak "Give exactly one motor port: $p" unless uc($p) =~ /^[A-D]$/;
    return ord(uc $p) - ord('A');
}

sub _motor {
    my ($self, $op, $ports, @args) = @_;
    return $self->direct($self->command->op($op, $self->{layer}, _ports($ports), @args), reply => 1);
}

sub motor_speed    { my ($s, $p, $v) = @_; my $c = $s->command->op(opOUTPUT_SPEED, $s->{layer}, _ports($p), $v)->op(opOUTPUT_START, $s->{layer}, _ports($p)); return $s->direct($c, reply => 1) }
sub motor_power    { my ($s, $p, $v) = @_; my $c = $s->command->op(opOUTPUT_POWER, $s->{layer}, _ports($p), $v)->op(opOUTPUT_START, $s->{layer}, _ports($p)); return $s->direct($c, reply => 1) }
sub motor_set_speed { my ($s, $p, $v) = @_; return $s->_motor(opOUTPUT_SPEED, $p, $v) }
sub motor_set_power { my ($s, $p, $v) = @_; return $s->_motor(opOUTPUT_POWER, $p, $v) }
sub motor_start    { my ($s, $p) = @_; return $s->_motor(opOUTPUT_START, $p) }
sub motor_stop     { my ($s, $p, $brake) = @_; return $s->_motor(opOUTPUT_STOP, $p // 'ABCD', $brake ? 1 : 0) }
sub motor_reset    { my ($s, $p) = @_; return $s->_motor(opOUTPUT_RESET, $p) }
sub motor_clear_count { my ($s, $p) = @_; return $s->_motor(opOUTPUT_CLR_COUNT, $p) }
sub motor_polarity { my ($s, $p, $pol) = @_; return $s->_motor(opOUTPUT_POLARITY, $p, $pol) }   # -1, 0 (toggle), 1

# move by degrees: ramp up, constant, ramp down (degrees); brake at the end
sub motor_step_speed { my ($s, $p, $speed, $up, $steady, $down, $brake) = @_; return $s->_motor(opOUTPUT_STEP_SPEED, $p, $speed, $up // 0, $steady, $down // 0, $brake ? 1 : 0) }
sub motor_step_power { my ($s, $p, $power, $up, $steady, $down, $brake) = @_; return $s->_motor(opOUTPUT_STEP_POWER, $p, $power, $up // 0, $steady, $down // 0, $brake ? 1 : 0) }
# run for milliseconds: ramp up, constant, ramp down
sub motor_time_speed { my ($s, $p, $speed, $up, $steady, $down, $brake) = @_; return $s->_motor(opOUTPUT_TIME_SPEED, $p, $speed, $up // 0, $steady, $down // 0, $brake ? 1 : 0) }
sub motor_time_power { my ($s, $p, $power, $up, $steady, $down, $brake) = @_; return $s->_motor(opOUTPUT_TIME_POWER, $p, $power, $up // 0, $steady, $down // 0, $brake ? 1 : 0) }

# two motors in sync: turn -200..200 (0 straight, 100 one motor stopped,
# 200 spinning on the spot); degrees or milliseconds, 0 = forever
sub motor_step_sync { my ($s, $p, $speed, $turn, $degrees, $brake) = @_; return $s->_motor(opOUTPUT_STEP_SYNC, $p, $speed, LC2($turn), LC4($degrees), $brake ? 1 : 0) }
sub motor_time_sync { my ($s, $p, $speed, $turn, $ms, $brake) = @_; return $s->_motor(opOUTPUT_TIME_SYNC, $p, $speed, LC2($turn), LC4($ms), $brake ? 1 : 0) }

sub motor_busy {
    my ($self, $ports) = @_;
    my $m = _ports($ports // 'ABCD');
    return $self->_op(sub { $_[0]->op(opOUTPUT_TEST, $self->{layer}, $m, $_[0]->reply('int8')) });
}

# wait until the motors finished a step or time command
sub motor_wait {
    my ($self, $ports, $timeout) = @_;
    my $deadline = time + ($timeout // 60);
    while ($self->motor_busy($ports)) {
        die "Timeout waiting for motors\n" if time > $deadline;
        select(undef, undef, undef, 0.05);
    }
    return 1;
}

# (speed, tacho count) of one motor
sub motor_read {
    my ($self, $port) = @_;
    my $n = _port_no($port);
    return $self->_op(sub { my $c = shift; $c->op(opOUTPUT_READ, $self->{layer}, $n, $c->reply('int8'), $c->reply('int32')) });
}

# position in degrees since the last reset or clear_count
sub motor_count {
    my ($self, $port) = @_;
    my $n = _port_no($port);
    return $self->_op(sub { $_[0]->op(opOUTPUT_GET_COUNT, $self->{layer}, $n, $_[0]->reply('int32')) });
}

sub motor_type {
    my ($self, $port) = @_;
    my ($type) = $self->sensor_type_mode(_port_no($port) + 16);
    return $type;
}

sub stop_all {
    my ($self) = @_;
    my $c = $self->command->op(opOUTPUT_STOP, $self->{layer}, 15, 0)
                          ->op(opINPUT_DEVICE, IN_STOP_ALL, $self->{layer});
    return $self->direct($c, reply => 1);
}

# ---- sensors ---------------------------------------------------------------
# ports 1..4 for the sensor ports, 'A'..'D' for a motor read as a sensor

sub _in_port {
    my ($self, $p) = @_;
    return ord(uc $p) - ord('A') + 16 if $p =~ /^[A-Da-d]$/;
    return $p - 1 if $p =~ /^[1-4]$/;
    return $p if $p =~ /^\d+$/ and $p >= 16 and $p <= 19;
    croak "Unknown sensor port: $p";
}

# devices on all ports: {1 => type, ..., 4 => type, A => type, ..., D => type}
sub devices {
    my ($self) = @_;
    my ($list, $changed) = $self->_op(sub {
        my $c = shift;
        $c->op(opINPUT_DEVICE_LIST, 32, $c->reply_bytes(32), $c->reply('int8'));
    });
    my $base = $self->{layer} * 4;
    my %d;
    $d{$_ + 1} = $list->[$base + $_] for 0 .. 3;
    $d{chr(ord('A') + $_)} = $list->[16 + $base + $_] for 0 .. 3;
    return \%d;
}

sub sensor_type_mode {
    my ($self, $port) = @_;
    my $n = $self->_in_port($port);
    return $self->_op(sub { my $c = shift; $c->op(opINPUT_DEVICE, IN_GET_TYPEMODE, $self->{layer}, $n, $c->reply('int8'), $c->reply('int8')) });
}

sub sensor_name {
    my ($self, $port) = @_;
    my $n = $self->_in_port($port);
    return $self->_op(sub { $_[0]->op(opINPUT_DEVICE, IN_GET_NAME, $self->{layer}, $n, 32, $_[0]->reply_string(32)) });
}

sub sensor_mode_name {
    my ($self, $port, $mode) = @_;
    my $n = $self->_in_port($port);
    return $self->_op(sub { $_[0]->op(opINPUT_DEVICE, IN_GET_MODENAME, $self->{layer}, $n, $mode, 32, $_[0]->reply_string(32)) });
}

sub sensor_symbol {
    my ($self, $port) = @_;
    my $n = $self->_in_port($port);
    return $self->_op(sub { $_[0]->op(opINPUT_DEVICE, IN_GET_SYMBOL, $self->{layer}, $n, 8, $_[0]->reply_string(8)) });
}

# (datasets, format, modes, views)
sub sensor_format {
    my ($self, $port) = @_;
    my $n = $self->_in_port($port);
    return $self->_op(sub { my $c = shift; $c->op(opINPUT_DEVICE, IN_GET_FORMAT, $self->{layer}, $n, map { $c->reply('int8') } 1 .. 4) });
}

sub sensor_connection {
    my ($self, $port) = @_;
    my $n = $self->_in_port($port);
    return $self->_op(sub { $_[0]->op(opINPUT_DEVICE, IN_GET_CONNECTION, $self->{layer}, $n, $_[0]->reply('int8')) });
}

sub _mode {
    my ($self, $port, $mode) = @_;
    return -1 unless defined $mode;
    return $mode if $mode =~ /^-?\d+$/;
    my ($type) = $self->sensor_type_mode($port);
    my $m = $MODES{$type}{lc $mode};
    croak "Unknown mode '$mode' for $port (" . ($DEVICE_TYPES{$type} // "type $type") . ")" unless defined $m;
    return $m;
}

sub _ready {
    my ($self, $sub, $rtype, $port, $mode, $values) = @_;
    my $n = $self->_in_port($port);
    my $m = $self->_mode($port, $mode);
    $values //= 1;
    my @v = $self->_op(sub {
        my $c = shift;
        $c->op(opINPUT_DEVICE, $sub, $self->{layer}, $n, 0, $m, $values, map { $c->reply($rtype) } 1 .. $values);
    });
    return wantarray ? @v : $v[0];
}

# read a sensor in a mode (number or name such as 'reflect'; undef keeps
# the current mode). SI units, percent or raw values; $values datasets
sub sensor_read     { my ($s, $p, $m, $n) = @_; return $s->_ready(IN_READY_SI,  'float', $p, $m, $n) }
sub sensor_read_pct { my ($s, $p, $m, $n) = @_; return $s->_ready(IN_READY_PCT, 'int8',  $p, $m, $n) }
sub sensor_read_raw { my ($s, $p, $m, $n) = @_; return $s->_ready(IN_READY_RAW, 'int32', $p, $m, $n) }

sub sensor_clear_all     { my ($s) = @_; return $s->direct($s->command->op(opINPUT_DEVICE, IN_CLR_ALL, $s->{layer}), reply => 1) }
sub sensor_clear_changes { my ($s, $p) = @_; return $s->direct($s->command->op(opINPUT_DEVICE, IN_CLR_CHANGES, $s->{layer}, $s->_in_port($p)), reply => 1) }

sub sensor_changes {
    my ($self, $port) = @_;
    my $n = $self->_in_port($port);
    return $self->_op(sub { $_[0]->op(opINPUT_DEVICE, IN_GET_CHANGES, $self->{layer}, $n, $_[0]->reply('float')) });
}

sub sensor_bumps {
    my ($self, $port) = @_;
    my $n = $self->_in_port($port);
    return $self->_op(sub { $_[0]->op(opINPUT_DEVICE, IN_GET_BUMPS, $self->{layer}, $n, $_[0]->reply('float')) });
}

# write bytes to a UART or I2C sensor
sub sensor_write {
    my ($self, $port, @bytes) = @_;
    my $n = $self->_in_port($port);
    return $self->direct($self->command->op(opINPUT_WRITE, $self->{layer}, $n, scalar(@bytes), @bytes), reply => 1);
}

# convenience readers for the EV3 sensors
sub touch_pressed { my ($s, $p) = @_; return 0 + ($s->sensor_read($p, 0) > 0) }
sub touch_bumps   { my ($s, $p) = @_; return $s->sensor_read($p, 1) }
sub reflected_light { my ($s, $p) = @_; return $s->sensor_read($p, 0) }   # percent
sub ambient_light   { my ($s, $p) = @_; return $s->sensor_read($p, 1) }   # percent
sub color {    # color name
    my ($s, $p) = @_;
    my $v = int($s->sensor_read($p, 2));
    return $COLORS[$v] // 'none';
}
sub color_rgb   { my ($s, $p) = @_; return $s->sensor_read_raw($p, 4, 3) }
sub distance_cm { my ($s, $p) = @_; return $s->sensor_read($p, 0) }
sub distance_inch { my ($s, $p) = @_; return $s->sensor_read($p, 1) }
sub ultrasonic_listen { my ($s, $p) = @_; return $s->sensor_read($p, 2) }
sub gyro_angle  { my ($s, $p) = @_; return $s->sensor_read($p, 0) }
sub gyro_rate   { my ($s, $p) = @_; return $s->sensor_read($p, 1) }
sub infrared_proximity { my ($s, $p) = @_; return $s->sensor_read($p, 0) }
# (heading, distance) of the beacon on each of the 4 channels
sub infrared_seek   { my ($s, $p) = @_; return $s->sensor_read($p, 1, 8) }
# button code pressed on the remote, for each of the 4 channels
sub infrared_remote { my ($s, $p) = @_; return $s->sensor_read($p, 2, 4) }

# ---- programs --------------------------------------------------------------

# start a compiled program (.rbf) on the brick, e.g. ../prjs/Demo/Demo.rbf.
# With reply => 0 the start is not confirmed: needed for MakeCode programs,
# which pause the brick software (and its bluetooth) while they run
sub run_program {
    my ($self, $path, %opt) = @_;
    my $c = $self->command;
    my ($size, $ip) = ($c->scratch(4), $c->scratch(4));
    $c->op(opFILE, FILE_LOAD_IMAGE, LC2(USER_SLOT), LCS($path), $size, $ip)
      ->op(opPROGRAM_START, USER_SLOT, $size, $ip, 0);
    return $self->direct($c, reply => $opt{reply} // 1);
}

sub stop_program {
    my ($self) = @_;
    return $self->direct($self->command->op(opPROGRAM_STOP, USER_SLOT), reply => 1);
}

sub program_status {
    my ($self) = @_;
    my $s = $self->_op(sub { $_[0]->op(opPROGRAM_INFO, PRG_GET_STATUS, USER_SLOT, $_[0]->reply('uint8')) });
    return $PROGRAM_STATUS{$s} // $s;
}

# ---- files (system commands) -----------------------------------------------
# remote paths are absolute, or relative to /home/root/lms2012/sys

sub _name { my $n = shift; croak "File name contains a NUL byte" if $n =~ /\0/; return $n . "\0" }

# write $data to a file on the brick
sub put_file {
    my ($self, $remote, $data) = @_;
    my (undef, $r) = $self->system_command(BEGIN_DOWNLOAD, pack('V', length $data) . _name($remote));
    my $handle = unpack 'C', $r;
    my $off = 0;
    while ($off < length $data) {
        my $chunk = substr($data, $off, CHUNK);
        $self->system_command(CONTINUE_DOWNLOAD, pack('C', $handle) . $chunk, ok => [END_OF_FILE]);
        $off += length $chunk;
    }
    return length $data;
}

# read a file from the brick
sub get_file {
    my ($self, $remote) = @_;
    my ($status, $r) = $self->system_command(BEGIN_UPLOAD, pack('v', CHUNK) . _name($remote), ok => [END_OF_FILE]);
    my ($size, $handle) = unpack 'VC', $r;
    my $data = substr($r, 5);
    while ($status != END_OF_FILE and length($data) < $size) {
        ($status, $r) = $self->system_command(CONTINUE_UPLOAD, pack('Cv', $handle, CHUNK), ok => [END_OF_FILE]);
        $data .= substr($r, 1);
    }
    return substr($data, 0, $size);
}

# entries of a directory: [{name, dir => 1}, {name, size, md5}, ...]
sub list_files {
    my ($self, $path) = @_;
    $path //= '/home/root/lms2012/prjs/';
    $path .= '/' unless $path =~ m{/\z};
    my ($status, $r) = $self->system_command(LIST_FILES, pack('v', CHUNK) . _name($path), ok => [END_OF_FILE]);
    my ($size, $handle) = unpack 'VC', $r;
    my $data = substr($r, 5);
    while ($status != END_OF_FILE and length($data) < $size) {
        ($status, $r) = $self->system_command(CONTINUE_LIST_FILES, pack('Cv', $handle, CHUNK), ok => [END_OF_FILE]);
        $data .= substr($r, 1);
    }
    return parse_file_list(substr($data, 0, $size));
}

sub parse_file_list {
    my ($text) = @_;
    my @e;
    for my $line (split /\n/, $text) {
        next if $line eq '' or $line eq './' or $line eq '../';
        if ($line =~ m{^(.*)/\z}) {
            push @e, {name => $1, dir => 1};
        } elsif ($line =~ /^([0-9A-Fa-f]{32}) ([0-9A-Fa-f]{8}) (.*)\z/) {
            push @e, {name => $3, size => hex($2), md5 => lc $1};
        } else {
            push @e, {name => $line};
        }
    }
    return @e;
}

sub make_dir    { my ($s, $p) = @_; $s->system_command(CREATE_DIR, _name($p)); return 1 }

# upload a MakeCode .uf2 file: unpacks it and writes each file where the
# brick's USB drive would put it. The .rbf launcher goes last, so it never
# points at a missing program. Returns ([remote path, bytes], ...)
sub put_uf2 {
    my ($self, $uf2) = @_;
    require LEGO::EV3::UF2;
    my @files = LEGO::EV3::UF2->read_file($uf2);
    croak "No files in $uf2" unless @files;
    my %dirs;
    for my $f (@files) {
        my $remote = LEGO::EV3::UF2->remote_path($f->{name});
        (my $dir = $remote) =~ s{[^/]*\z}{};
        $dirs{$dir} = 1 if length $dir;
    }
    # create missing folders; the brick answers NO_PERMISSION for an existing one
    for my $dir (sort keys %dirs) {
        $self->make_dir($dir) unless eval { $self->list_files($dir); 1 };
    }
    my @done;
    for my $f (sort { ($a->{name} =~ /\.rbf\z/) <=> ($b->{name} =~ /\.rbf\z/) } @files) {
        my $remote = LEGO::EV3::UF2->remote_path($f->{name});
        $self->put_file($remote, $f->{data});
        push @done, [$remote, length $f->{data}];
    }
    return @done;
}
sub delete_file { my ($s, $p) = @_; $s->system_command(DELETE_FILE, _name($p)); return 1 }

sub close_handle {
    my ($self, $handle) = @_;
    $self->system_command(CLOSE_FILEHANDLE, pack('C', $handle), ok => [UNKNOWN_HANDLE]);
    return 1;
}

# ---- mailboxes -------------------------------------------------------------

# bytes of the running user program's globals
sub memory_read {
    my ($self, $offset, $size) = @_;
    my $bytes = $self->_op(sub {
        my $c = shift;
        $c->op(opMEMORY_READ, LEGO::EV3::Command::LC2(1), 0, LEGO::EV3::Command::LC4($offset),
               LEGO::EV3::Command::LC4($size), $c->reply_bytes($size));
    });
    return pack 'C*', @$bytes;
}

# what a compiled program has sent to its SEND boxes, from
# LEGO::EV3::Compiler->send_slots: ({box, count, text, value}, ...)
sub read_sends {
    my ($self, @slots) = @_;
    return unless @slots;
    my $mem = $self->memory_read(0, $slots[-1][1] + 44);
    return map {
        my ($box, $off) = @$_;
        my ($count, $kind, $number) = unpack 'f<f<f<', substr($mem, $off, 12);
        (my $text = substr($mem, $off + 12, 32)) =~ s/\0.*\z//s;
        {box => $box, count => $count, text => $kind == 2 ? 1 : 0, value => $kind == 2 ? $text : $number};
    } @slots;
}

# what a compiled program's screen shows, from
# LEGO::EV3::Compiler->screen_mirror: {count, lines => [text, ...]}
sub read_screen {
    my ($self, $mirror) = @_;
    my $size = 4 + $mirror->{lines} * $mirror->{width};
    my $mem = '';
    # a reply holds at most about 1 KB of globals
    for (my $at = 0; $at < $size; $at += 1000) {
        $mem .= $self->memory_read($mirror->{offset} + $at, $size - $at < 1000 ? $size - $at : 1000);
    }
    my $count = unpack 'f<', $mem;
    my @lines = map {
        (my $t = substr($mem, 4 + $_ * $mirror->{width}, $mirror->{width})) =~ s/\0.*\z//s;
        $t;
    } 0 .. $mirror->{lines} - 1;
    return {count => $count, lines => \@lines};
}

# messages to and from a program on the brick (Messaging blocks)

sub mailbox_send {
    my ($self, $name, $payload) = @_;
    croak "Mailbox name too long" if length($name) > 254;
    my $p = _name($name);
    $self->system_command(WRITEMAILBOX, pack('C', length $p) . $p . pack('v', length $payload) . $payload, reply => 0);
    return 1;
}
sub mailbox_send_text   { my ($s, $n, $t) = @_; return $s->mailbox_send($n, _name($t)) }
sub mailbox_send_number { my ($s, $n, $v) = @_; return $s->mailbox_send($n, pack('f<', $v)) }
sub mailbox_send_logic  { my ($s, $n, $v) = @_; return $s->mailbox_send($n, pack('C', $v ? 1 : 0)) }

# wait for a message from the brick: (name, raw payload), or () on timeout
sub mailbox_read {
    my ($self, $timeout) = @_;
    $timeout //= 5;
    my $deadline = time + $timeout;
    while (!@{$self->{_mailbox}}) {
        my $left = $deadline - time;
        last if $left < 0;
        $self->_guard(sub {
            my $t = $self->transport;
            return unless $t->pending($left > 1 ? 1 : $left);
            my $frame = $t->read_frame;
            $self->_take_mailbox($frame);
        });
    }
    my $m = shift @{$self->{_mailbox}} or return;
    return @$m;
}

sub mailbox_decode_text   { my $p = shift; $p =~ s/\0.*\z//s; return $p }
sub mailbox_decode_number { return unpack 'f<', shift }
sub mailbox_decode_logic  { return unpack('C', shift) ? 1 : 0 }


package LEGO::EV3::Display;

# collects drawing operations into one direct command, see LEGO::EV3::draw

use strict; use warnings;
use LEGO::EV3::Command qw(LC2 LCS);

sub new { my ($class, $c) = @_; return bless {c => $c}, $class }

sub _d { my ($self, @a) = @_; $self->{c}->op(LEGO::EV3::opUI_DRAW, @a); return $self }

sub clear       { $_[0]->_d(LEGO::EV3::DRAW_CLEAN) }
sub topline     { $_[0]->_d(LEGO::EV3::DRAW_TOPLINE, $_[1] ? 1 : 0) }
sub font        { $_[0]->_d(LEGO::EV3::DRAW_SELECT_FONT, $_[1]) }     # 0 normal, 1 small, 2 large
sub pixel       { my ($s, $col, $x, $y) = @_; $s->_d(LEGO::EV3::DRAW_PIXEL, $col, $x, $y) }
sub line        { my ($s, $col, @xy) = @_; $s->_d(LEGO::EV3::DRAW_LINE, $col, @xy[0..3]) }
sub dotline     { my ($s, $col, $x0, $y0, $x1, $y1, $on, $off) = @_; $s->_d(LEGO::EV3::DRAW_DOTLINE, $col, $x0, $y0, $x1, $y1, $on, $off) }
sub circle      { my ($s, $col, $x, $y, $r) = @_; $s->_d(LEGO::EV3::DRAW_CIRCLE, $col, $x, $y, $r) }
sub fill_circle { my ($s, $col, $x, $y, $r) = @_; $s->_d(LEGO::EV3::DRAW_FILLCIRCLE, $col, $x, $y, $r) }
sub rect        { my ($s, $col, $x, $y, $w, $h) = @_; $s->_d(LEGO::EV3::DRAW_RECT, $col, $x, $y, $w, $h) }
sub fill_rect   { my ($s, $col, $x, $y, $w, $h) = @_; $s->_d(LEGO::EV3::DRAW_FILLRECT, $col, $x, $y, $w, $h) }
sub invert_rect { my ($s, $x, $y, $w, $h) = @_; $s->_d(LEGO::EV3::DRAW_INVERSERECT, $x, $y, $w, $h) }
sub fill_window { my ($s, $col, $y0, $y1) = @_; $s->_d(LEGO::EV3::DRAW_FILLWINDOW, $col, $y0, $y1) }
sub text        { my ($s, $col, $x, $y, $str) = @_; $s->_d(LEGO::EV3::DRAW_TEXT, $col, $x, $y, LCS($str)) }
sub bmpfile     { my ($s, $col, $x, $y, $file) = @_; $s->_d(LEGO::EV3::DRAW_BMPFILE, $col, $x, $y, LCS($file)) }
sub store       { $_[0]->_d(LEGO::EV3::DRAW_STORE, $_[1] // 0) }
sub restore     { $_[0]->_d(LEGO::EV3::DRAW_RESTORE, $_[1] // 0) }

1;
