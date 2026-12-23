#!/usr/bin/perl

# command line tool for a LEGO Mindstorms EV3 brick, see --help

use strict; use warnings;

use FindBin;
use lib "$FindBin::Bin/lib";

use Getopt::Long qw(:config require_order bundling);
use LEGO::EV3;

my %o = (address => $ENV{EV3_ADDRESS} // '00:16:53:51:23:FF');
GetOptions(\%o, 'address|a=s', 'channel=i', 'wifi|w', 'host=s', 'serial-number=s',
           'usb|u', 'device=s', 'serial|s=s', 'layer=i', 'help|h')
    or usage(2);
usage(0) if $o{help};

# compile a program IR (.json) without a brick
if (($ARGV[0] // '') eq 'compile') {
    my (undef, $in, $out) = @ARGV;
    die "Usage: $0 compile PROGRAM.json [OUT.rbf]\n" unless defined $in;
    my $rbf = compile_ir($in);
    ($out //= $in) =~ s/\.json\z//;
    $out .= '.rbf' unless $out =~ /\.rbf\z/;
    open(my $fh, '>:raw', $out) or die "Error writing $out: $!\n";
    print $fh $rbf;
    close($fh) or die "Error writing $out: $!\n";
    printf "%s: %d bytes\n", $out, length $rbf;
    exit 0;
}

my %conn = (layer => $o{layer} // 0);
if ($o{wifi} or defined $o{host}) {
    %conn = (%conn, wifi => 1, host => $o{host}, serial_number => $o{'serial-number'});
} elsif ($o{usb} or defined $o{device}) {
    %conn = (%conn, usb => 1, device => $o{device});
} elsif (defined $o{serial}) {
    %conn = (%conn, serial => $o{serial});
} else {
    %conn = (%conn, bluetooth => $o{address}, channel => $o{channel});
}
my $ev3 = LEGO::EV3->new(%conn);

my $cmd = shift(@ARGV) // 'tone';
my %commands = (
    ping => sub { $ev3->ping; print "ok\n" },
    info => sub {
        my $i = $ev3->info;
        printf "%-16s %s\n", $_, $i->{$_} // '' for qw(name firmware firmware_build hardware os);
        printf "%-16s %.2f V, %.3f A, %d%%\n", 'battery', @{$i}{qw(battery_voltage battery_current battery_level)};
        printf "%-16s %d KB free of %d KB\n", 'memory', @{$i}{qw(memory_free memory_total)};
        printf "%-16s %s\n", 'sd card', $i->{sdcard} ? "$i->{sdcard_free} KB free of $i->{sdcard_total} KB" : 'none';
        printf "%-16s %d%%\n", 'volume', $i->{volume};
        printf "%-16s %s\n", 'sleep', $i->{sleep_minutes} ? "$i->{sleep_minutes} min" : 'never';
    },
    tone   => sub { $ev3->play_tone($ARGV[0] // 2, $ARGV[1] // 1000, $ARGV[2] // 100) },
    sound  => sub { $ev3->play_sound(need('FILE'), $ARGV[1] // 50) },
    'stop-sound' => sub { $ev3->stop_sound },
    volume => sub { @ARGV ? $ev3->set_volume($ARGV[0]) : print $ev3->volume, "\n" },
    led    => sub { $ev3->set_led(need('PATTERN')) },
    buttons => sub { print join(' ', $ev3->buttons) || 'none', "\n" },
    display => sub { $ev3->display_text(@ARGV) },
    clear  => sub { $ev3->display_clear },
    name   => sub { @ARGV ? $ev3->set_brick_name($ARGV[0]) : print $ev3->brick_name, "\n" },
    sleep  => sub { @ARGV ? $ev3->set_sleep_minutes($ARGV[0]) : print $ev3->sleep_minutes, "\n" },
    battery => sub { printf "%.2f V, %.3f A, %d%%\n", $ev3->battery_voltage, $ev3->battery_current, $ev3->battery_level },

    motor => sub {
        my ($ports, $what, @a) = (need('PORTS'), $ARGV[1] // 'read', @ARGV[2..$#ARGV]);
        my %m = (
            speed => sub { $ev3->motor_speed($ports, $a[0] // 50) },
            power => sub { $ev3->motor_power($ports, $a[0] // 50) },
            stop  => sub { $ev3->motor_stop($ports, ($a[0] // '') eq 'brake') },
            step  => sub { $ev3->motor_step_speed($ports, $a[0] // 50, 0, $a[1] // 360, 0, 1); $ev3->motor_wait($ports) },
            time  => sub { $ev3->motor_time_speed($ports, $a[0] // 50, 0, $a[1] // 1000, 0, 1); $ev3->motor_wait($ports) },
            reset => sub { $ev3->motor_reset($ports); $ev3->motor_clear_count($ports) },
            read  => sub { for my $p (split //, uc $ports) { printf "%s: speed %d, position %d\n", $p, $ev3->motor_read($p) } },
        );
        ($m{$what} // usage(2))->();
    },
    sync => sub {
        my ($ports, $speed, $turn, $deg) = (need('PORTS'), $ARGV[1] // 50, $ARGV[2] // 0, $ARGV[3] // 360);
        $ev3->motor_step_sync($ports, $speed, $turn, $deg, 1);
        $ev3->motor_wait($ports);
    },
    'stop-all' => sub { $ev3->stop_all },

    sensors => sub {
        my $d = $ev3->devices;
        my $found = 0;
        for my $p (qw(1 2 3 4 A B C D)) {
            my $t = $d->{$p};
            next if $t == LEGO::EV3::TYPE_NONE;
            my $desc = $LEGO::EV3::DEVICE_TYPES{$t} // "type $t";
            my $extra = '';
            if ($t != LEGO::EV3::TYPE_ERROR) {
                my (undef, $mode) = $ev3->sensor_type_mode($p);
                $extra = sprintf ", mode %d (%s), value %s", $mode, $ev3->sensor_mode_name($p, $mode),
                    join(' ', map { fmt($_) } $ev3->sensor_read($p));
            }
            print "$p: $desc$extra\n";
            $found++;
        }
        print "no sensors or motors connected\n" unless $found;
    },
    sensor => sub {
        my $p = need('PORT');
        my @v = $ev3->sensor_read($p, $ARGV[1], $ARGV[2] // 1);
        print join(' ', map { fmt($_) } @v), "\n";
    },

    ls => sub {
        for my $e ($ev3->list_files($ARGV[0])) {
            print $e->{dir} ? "$e->{name}/\n" : sprintf("%8d  %s\n", $e->{size} // 0, $e->{name});
        }
    },
    get => sub {
        my $remote = need('REMOTE');
        my $data = $ev3->get_file($remote);
        if (defined $ARGV[1] and $ARGV[1] ne '-') {
            open(my $fh, '>:raw', $ARGV[1]) or die "Error writing $ARGV[1]: $!\n";
            print $fh $data;
            close($fh) or die "Error writing $ARGV[1]: $!\n";
        } else {
            binmode STDOUT;
            print $data;
        }
    },
    put => sub {
        my ($local, $remote) = (need('LOCAL'), $ARGV[1] // die "Missing REMOTE\n");
        open(my $fh, '<:raw', $local) or die "Error reading $local: $!\n";
        my $data = do { local $/; <$fh> };
        printf "%d bytes written\n", $ev3->put_file($remote, $data);
    },
    'upload-uf2' => sub {
        my $file = need('FILE.uf2');
        my @done = $ev3->put_uf2($file);
        printf "%-45s %7d bytes\n", @$_ for @done;
        if (($ARGV[1] // '') eq 'run') {
            my ($rbf) = grep { /\.rbf\z/ } map { $_->[0] } @done;
            die "No .rbf program in $file\n" unless $rbf;
            # a MakeCode program pauses the brick software: no reply comes
            $ev3->run_program($rbf, reply => 0);
            print "started $rbf (bluetooth is off until the program ends: back button)\n";
        }
    },
    load => sub {
        # compile, upload to ../prjs/NAME/NAME.rbf and optionally start
        my $in = need('PROGRAM.json');
        my $name = $ARGV[1] && $ARGV[1] !~ /^(run|watch)\z/ ? $ARGV[1] : program_name($in);
        die "Program names are letters, digits, - and _\n" unless $name =~ /^[\w-]{1,32}\z/;
        my $rbf = compile_ir($in);
        my $remote = "../prjs/$name/$name.rbf";
        $ev3->put_file($remote, $rbf);
        printf "%-45s %7d bytes\n", $remote, length $rbf;
        if (grep { $_ eq 'run' } @ARGV[1 .. $#ARGV]) {
            $ev3->run_program($remote);
            print "started $remote\n";
            # on the same connection: a new one can take longer than the program
            watch_program() if grep { $_ eq 'watch' } @ARGV[1 .. $#ARGV];
        }
    },
    screen => sub {
        # what the brick's screen shows, as a PBM image (or text)
        my $rows = $ev3->screen;
        if (defined $ARGV[0]) {
            open(my $fh, '>:raw', $ARGV[0]) or die "Error writing $ARGV[0]: $!\n";
            print $fh "P1\n178 128\n", map { join(' ', @$_) . "\n" } @$rows;
            close($fh) or die "Error writing $ARGV[0]: $!\n";
        } else {
            for (my $y = 0; $y < @$rows; $y += 2) {
                print join('', map { $rows->[$y][$_] || $rows->[$y + 1][$_] ? '#' : ' ' } 0 .. 177) =~ s/\s+\z//r, "\n";
            }
        }
    },
    rm    => sub { $ev3->delete_file(need('REMOTE')) },
    mkdir => sub { $ev3->make_dir(need('REMOTE')) },
    run   => sub { $ev3->run_program(need('PROGRAM')) },
    stop  => sub { $ev3->stop_program },
    status => sub { print $ev3->program_status, "\n" },

    send => sub {
        my ($box, $val) = (need('MAILBOX'), $ARGV[1] // die "Missing VALUE\n");
        my $type = $ARGV[2] // 'text';
        $type eq 'number' ? $ev3->mailbox_send_number($box, $val)
      : $type eq 'logic'  ? $ev3->mailbox_send_logic($box, $val)
      :                     $ev3->mailbox_send_text($box, $val);
    },
    # prints what a running compiled program SENDs, until it stops
    watch => sub { watch_program() },
    recv => sub {
        my ($box, $payload) = $ev3->mailbox_read($ARGV[0] // 10);
        die "No message received\n" unless defined $box;
        my $text = LEGO::EV3::mailbox_decode_text($payload);
        my $shown = $text =~ /^[[:print:]]*\z/ && length($payload) != 4 ? $text
                  : length($payload) == 4 ? fmt(LEGO::EV3::mailbox_decode_number($payload))
                  : unpack('H*', $payload);
        print "$box: $shown\n";
    },
);

my $code = $commands{$cmd} or do { warn "Unknown command: $cmd\n"; usage(2) };
$code->();
exit 0;

sub need {
    my ($what) = @_;
    return $ARGV[0] // die "Missing $what\n";
}

sub fmt {
    my ($v) = @_;
    return $v == int($v) ? int($v) : sprintf('%.2f', $v);
}

sub usage {
    my ($exit) = @_;
    print <<'EOF';
usage: mindstorms-ev3.pl [connection] command [arguments]

connection (default: bluetooth to $EV3_ADDRESS or 00:16:53:51:23:FF)
  -a, --address ADDR       bluetooth address of the brick
      --channel N          rfcomm channel (1)
  -w, --wifi               wifi; finds the brick by its beacon
      --host HOST          wifi to this address (with --serial-number)
      --serial-number SN   serial number for wifi (from the beacon)
  -u, --usb                usb; finds the brick's hidraw device
      --device DEVICE      usb through this hidraw device, e.g. /dev/hidraw3
  -s, --serial DEVICE      serial device, e.g. /dev/rfcomm0
      --layer N            daisy chained brick 0..3

commands
  ping | info | battery
  tone [VOLUME FREQ MS]       sound FILE [VOLUME]      stop-sound
  volume [N]                  led PATTERN              buttons
  display LINE...             clear
  name [NEW]                  sleep [MINUTES]
  motor PORTS speed|power N   motor PORTS stop [brake] motor PORTS read
  motor PORTS step SPEED DEG  motor PORTS time SPEED MS
  motor PORTS reset           sync PORTS SPEED TURN DEG
  stop-all
  sensors                     sensor PORT [MODE [VALUES]]
  ls [PATH]  get REMOTE [LOCAL]  put LOCAL REMOTE  rm REMOTE  mkdir PATH
  run PROGRAM.rbf             stop                     status
  upload-uf2 FILE.uf2 [run]   upload a MakeCode program (and start it)
  screen [FILE.pbm]           what the screen shows (as text, or a PBM image)
  compile PROGRAM.json [OUT.rbf]   compile a program (no brick needed)
  load PROGRAM.json [NAME] [run [watch]]   compile, upload to ../prjs/NAME/ (start, and watch)
  send MAILBOX VALUE [text|number|logic]   recv [TIMEOUT]
  watch PROGRAM.json          what the running program SENDs, PRINTs and reads, until it stops

LED patterns: off green red orange, with _flash or _pulse
Sensor ports 1-4, motor ports A-D; modes by number or name (reflect, ambient,
color, cm, angle, rate, proximity, touch, ...)
EOF
    exit $exit;
}

sub read_text {
    my ($file) = @_;
    open(my $fh, '<:encoding(UTF-8)', $file) or die "Error reading $file: $!\n";
    local $/;
    return scalar <$fh>;
}

# a program IR (mindstorms-basic/docs/ir.md) to .rbf bytes
sub compile_ir {
    my ($file) = @_;
    require LEGO::EV3::Compiler;
    my $rbf = eval { LEGO::EV3::Compiler->compile_json(read_text($file))->image };
    die "$file: $@" unless defined $rbf;
    return $rbf;
}

sub program_name {
    my ($file) = @_;
    require JSON::PP;
    my $name = eval { JSON::PP->new->decode(read_text($file))->{name} };
    ($name //= $file) =~ s{.*/}{};
    $name =~ s/\.json\z//;
    $name =~ s/[^\w-]+/_/g;
    return $name;
}

# what a running program SENDs, PRINTs and reads, until it stops
sub watch_program {
    require LEGO::EV3::Compiler;
    require JSON::PP;
    my $ir = JSON::PP->new->decode(read_text(need('PROGRAM.json')));
    my @slots = LEGO::EV3::Compiler->send_slots($ir);
    my $mirror = LEGO::EV3::Compiler->screen_mirror($ir);
    my @reads = LEGO::EV3::Compiler->sensor_reads($ir);
    my $sensors = '';
    die "The program has no SEND, PRINT or sensor\n" unless @slots or $mirror or @reads;
    my (%seen, @screen);
    my ($polls, $shown) = (0, 0);
    while (1) {
        last if ++$polls % 5 == 0 and $ev3->program_status eq 'stopped';
        for my $m ($ev3->read_sends(@slots)) {
            next unless $m->{count} == int $m->{count} and $m->{count} > ($seen{$m->{box}} // 0);
            $seen{$m->{box}} = $m->{count};
            print "$m->{box}: ", ($m->{text} ? $m->{value} : fmt($m->{value})), "\n";
        }
        if ($mirror) {
            my $s = $ev3->read_screen($mirror);
            if ($s->{count} == int $s->{count} and $s->{count} > $shown) {
                $shown = $s->{count};
                # the screen lines that changed
                for my $i (0 .. $#{$s->{lines}}) {
                    my $l = $s->{lines}[$i];
                    print "screen @{[$i + 1]}: $l\n" unless ($screen[$i] // "") eq $l;
                    $screen[$i] = $l;
                }
            }
        }
        # the sensors it reads, every other poll, when they change
        if (@reads and $polls % 2) {
            my $now = join ', ', map {
                my $v = $_->{sensor} eq 'rotation' ? $ev3->motor_count($_->{port})
                      : fmt($ev3->sensor_read($_->{port}, $_->{mode}));
                "$_->{sensor} $_->{port}: $v";
            } @reads;
            print "sensors: $now\n" if $now ne $sensors;
            $sensors = $now;
        }
        select undef, undef, undef, 0.15;
    }
    print "the program ended\n";
}
