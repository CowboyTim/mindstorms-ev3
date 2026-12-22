# perl-mindstorms-ev3

Control a LEGO Mindstorms EV3 brick from Perl, with the standard LEGO
firmware. Pure Perl, core modules only: no `Net::Bluetooth` or other XS.

- `lib/LEGO/EV3.pm`: the library
- `mindstorms-ev3.pl`: command line tool
- `t/`: offline tests (`prove -l t/`)

## Connections

| Connection | How | Tested |
|---|---|---|
| Bluetooth | RFCOMM socket, channel 1 (Linux bluez) | yes, firmware V1.10E |
| Serial device | e.g. `/dev/rfcomm0` bound with `rfcomm` | no |
| Wi-Fi | TCP 5555, found by its UDP beacon on 3015 | no |
| USB | Linux hidraw (`/dev/hidrawN`), found automatically | no |

Pair the brick first (`bluetoothctl`, PIN `1234` by default). Only one
program can be connected to the brick at a time.

After a Bluetooth connection closes, the brick refuses new connections for a
few seconds, until the link drops. Connecting waits for that, so separate
runs of the tool take about 5 seconds longer each. A script that keeps one
`LEGO::EV3` object open doesn't have that wait.

## Command line

```
./mindstorms-ev3.pl                       # beep (bluetooth 00:16:53:51:23:FF)
./mindstorms-ev3.pl -a 00:16:53:AA:BB:CC info
EV3_ADDRESS=00:16:53:AA:BB:CC ./mindstorms-ev3.pl sensors
./mindstorms-ev3.pl --usb battery
./mindstorms-ev3.pl --wifi 192.168.1.20 --serial-number 00165351AABB ls
./mindstorms-ev3.pl motor BC speed 40
./mindstorms-ev3.pl sync BC 40 0 720       # drive straight for two wheel turns
./mindstorms-ev3.pl sensor 3 color
./mindstorms-ev3.pl put prog.rbf ../prjs/Mine/prog.rbf
./mindstorms-ev3.pl run ../prjs/Mine/prog.rbf
./mindstorms-ev3.pl upload-uf2 lego-MyProg.uf2 run   # MakeCode program, then start it
./mindstorms-ev3.pl display "Hello" "world"
```

`./mindstorms-ev3.pl --help` lists all commands.

## Library

```perl
use lib 'lib';
use LEGO::EV3;

my $ev3 = LEGO::EV3->new('00:16:53:51:23:FF');   # or (usb => 1), (wifi => 1), (serial => '/dev/rfcomm0')

$ev3->play_tone(10, 440, 500, wait => 1);
printf "%s, %.2f V\n", $ev3->firmware_version, $ev3->battery_voltage;
$ev3->set_led('orange_pulse');

$ev3->motor_step_speed('A', 50, 0, 360, 0, 1);      # one turn, then brake
$ev3->motor_wait('A');
my ($speed, $position) = $ev3->motor_read('A');

my $devices = $ev3->devices;                        # {1 => 29, ..., A => 7, ...}
print $ev3->color(3), " ", $ev3->distance_cm(4), "\n";

$ev3->draw(sub { $_[0]->clear->text(1, 10, 10, 'hi')->circle(1, 80, 60, 20) });

$ev3->put_file('../prjs/test/a.txt', "data");
print $_->{name}, "\n" for $ev3->list_files('../prjs/');

$ev3->mailbox_send_text('abc', 'go');
my ($box, $payload) = $ev3->mailbox_read(10);
```

What it covers:

- **Sound:** tones, `.rsf` sound files, volume.
- **Brick:** versions, battery, memory, SD card and USB stick, brick name,
  sleep timer, Bluetooth and Wi-Fi on/off, Bluetooth visibility.
- **LED and buttons:** LED patterns, button state, short and long presses.
- **Display:** text, fonts, pixels, lines, rectangles, circles, `.rgf`
  pictures. Calls are batched into one command.
- **Motors:** speed and power, move by degrees or by time with ramps, two
  motors in sync, busy status and waiting, position, polarity, reset.
- **Sensors:** device list, type and mode, names, readings in SI units,
  percent or raw, change and bump counters, writing to UART and I2C sensors.
  Shortcuts for touch, color, ultrasonic, gyro and infrared.
- **Programs:** run and stop `.rbf` programs, program status. Upload MakeCode
  `.uf2` files over Bluetooth, instead of copying them to the USB drive.
- **Files:** list, upload, download, delete, make folders.
- **Mailboxes:** send text, numbers and logic values to a program on the
  brick, and receive messages from it.
- **Daisy chaining:** select a brick in the chain with `layer => 1..3`.

Opcodes that aren't wrapped can be sent directly:

```perl
use LEGO::EV3::Command qw(LCS);
my $c = $ev3->command;
$c->op(LEGO::EV3::opUI_READ, LEGO::EV3::GET_FW_VERS, 16, $c->reply_string(16));
my ($fw) = $ev3->direct($c);
```

Remote paths are absolute, or relative to `/home/root/lms2012/sys`, so user
projects are under `../prjs/`.
