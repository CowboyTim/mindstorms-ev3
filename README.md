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
| USB | Linux hidraw (`/dev/hidrawN`), found automatically | yes, without sudo using the udev rule |

Pair the brick first (`bluetoothctl`, PIN `1234` by default). Only one
program can be connected to the brick at a time.

After a Bluetooth connection closes, the brick refuses new connections for a
few seconds, until the link drops. Connecting waits for that, so separate
runs of the tool take about 5 seconds longer each. A script that keeps one
`LEGO::EV3` object open doesn't have that wait.

### USB without sudo

By default only root can open the brick's USB device (`/dev/hidrawN`). The
udev rule in `udev/70-lego-ev3.rules` gives access to the user logged in at
the computer, and to members of the `plugdev` group (for logins over SSH).

1. Install the rule and reload udev:

   ```
   sudo install -m 644 udev/70-lego-ev3.rules /etc/udev/rules.d/
   sudo udevadm control --reload-rules
   ```

2. Unplug the brick and plug it in again, or apply the rule to the device
   that is already there:

   ```
   sudo udevadm trigger --action=add --subsystem-match=hidraw
   ```

3. For access over SSH, or without a desktop session, add yourself to
   `plugdev` and log in again. Debian and Ubuntu have the group already; on
   other distributions create it first with `sudo groupadd --system plugdev`.

   ```
   sudo usermod -aG plugdev $USER
   ```

Check that it worked: `./mindstorms-ev3.pl --usb battery` runs without
`sudo`. To see the permissions, find the brick's device with
`grep -l 0694 /sys/class/hidraw/*/device/uevent`. Then run `ls -l` on its
`/dev/hidrawN`: it should belong to group `plugdev` with mode `crw-rw----`.
`getfacl` on it should list your user, if you're logged in at the computer.
If it doesn't work, `udevadm test /sys/class/hidraw/hidrawN` shows which
rules apply and any error in them.

## Command line

```
./mindstorms-ev3.pl                       # beep (bluetooth 00:16:53:51:23:FF)
./mindstorms-ev3.pl -a 00:16:53:AA:BB:CC info
EV3_ADDRESS=00:16:53:AA:BB:CC ./mindstorms-ev3.pl sensors
./mindstorms-ev3.pl --usb battery
./mindstorms-ev3.pl --host 192.168.1.20 --serial-number 00165351AABB ls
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

## Writing programs for the brick

`LEGO::EV3::Program` builds `.rbf` programs, the bytecode the LEGO firmware
runs itself. No MakeCode is needed, and the brick stays reachable over
Bluetooth while the program runs.

```perl
use LEGO::EV3::Program;

my $p = LEGO::EV3::Program->new;
my $n = $p->var('n');
$p->clear->light('orange')->print(1, 'Hello from Perl!')->set($n, 0);
$p->label('loop');
$p->add($n, 1)->print_number(3, $n)->beep(10, 440, 100)->wait(500);
$p->jump_if('LT', $n, 5, 'loop');
$p->wait_button('enter')->light('green');

$ev3->put_file('../prjs/Count/Count.rbf', $p->image);
$ev3->run_program('../prjs/Count/Count.rbf');
my $uf2 = $p->uf2('Count');    # or a .uf2 for the brick's USB drive
```

Statements: `clear`, `print`, `print_number`, `set`, `add`, `subtract`,
`multiply`, `divide`, `label`, `jump`, `jump_if`, `light`, `beep`, `wait`,
`wait_button`, `motor`, `stop`, `read_sensor`; anything else with
`op($opcode, @params)`. See `examples/count-demo.pl`.

### Compiling programs from the IDE

`LEGO::EV3::Compiler` compiles a program in the IDE's program format (the
Program IR, `mindstorms-basic/docs/ir.md`) to an `.rbf`. It's the reference
for the IDE's JavaScript compiler, which gives the same bytes; the examples
are in `mindstorms-basic/programs/`.

```sh
perl mindstorms-ev3.pl compile mindstorms-basic/programs/square.json    # writes square.rbf
perl mindstorms-ev3.pl load mindstorms-basic/programs/square.json run   # upload to ../prjs/square/ and start
```

### Mailboxes with compiled programs

`SEND` and `RECEIVE` in a compiled program talk to the computer:

```sh
perl mindstorms-ev3.pl --device /dev/ev3 load prog.json Prog run watch   # start it, print what it SENDs, PRINTs and reads
perl mindstorms-ev3.pl --device /dev/ev3 watch prog.json     # the same for a program already running
perl mindstorms-ev3.pl --device /dev/ev3 send in 21 number   # for RECEIVE "in", X
```

`RECEIVE` is a real EV3 mailbox. `SEND` writes into a slot in the
program's memory that `watch` reads, because on USB the brick can't send
a mailbox message to a computer. See `mindstorms-basic/docs/ir.md`.

### Raw opcodes

Opcodes that aren't wrapped can be sent directly:

```perl
use LEGO::EV3::Command qw(LCS);
my $c = $ev3->command;
$c->op(LEGO::EV3::opUI_READ, LEGO::EV3::GET_FW_VERS, 16, $c->reply_string(16));
my ($fw) = $ev3->direct($c);
```

Remote paths are absolute, or relative to `/home/root/lms2012/sys`, so user
projects are under `../prjs/`.
