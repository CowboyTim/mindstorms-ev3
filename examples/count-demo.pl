#!/usr/bin/perl

# a small EV3 program built in Perl: counts to 5 with beeps, then waits for
# the centre button. Writes CountDemo.rbf and CountDemo.uf2, and with an
# address uploads it to the brick and starts it.
#
#   perl examples/count-demo.pl                       # just write the files
#   perl examples/count-demo.pl 00:16:53:51:23:FF     # and run it on the brick

use strict; use warnings;

use FindBin;
use lib "$FindBin::Bin/../lib";

use LEGO::EV3;
use LEGO::EV3::Program;

my $p = LEGO::EV3::Program->new;
my $n = $p->var('n');

$p->clear->light('orange')->print(1, 'Hello from Perl!')->set($n, 0);
$p->label('loop');
$p->add($n, 1)->print(3, 'Count:')->print_number(4, $n)->beep(10, 440, 100)->wait(500);
$p->jump_if('LT', $n, 5, 'loop');
$p->print(6, 'Press the centre')->print(7, 'button to stop');
$p->wait_button('enter');
$p->light('green')->print(6, 'Bye!')->print(7, '')->beep(10, 880, 200)->wait(1000);

for (['CountDemo.rbf', $p->image], ['CountDemo.uf2', $p->uf2('CountDemo')]) {
    open(my $fh, '>:raw', $_->[0]) or die "Error writing $_->[0]: $!\n";
    print $fh $_->[1];
    close $fh;
    printf "wrote %s (%d bytes)\n", $_->[0], length $_->[1];
}

if (my $addr = shift) {
    my $ev3 = LEGO::EV3->new($addr);
    my $remote = '../prjs/CountDemo/CountDemo.rbf';
    $ev3->make_dir('../prjs/CountDemo/') unless eval { $ev3->list_files('../prjs/CountDemo/'); 1 };
    $ev3->put_file($remote, $p->image);
    $ev3->run_program($remote);
    print "started $remote\n";
}
