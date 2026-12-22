package LEGO::EV3::UF2;

# Read UF2 files as made by MakeCode for EV3. These are "file container"
# UF2 files: every 512 byte block carries part of a named file, such as
# Projects/Name.elf and Projects/Name.rbf.

use strict; use warnings;

use Carp qw(croak);

use constant {
    BLOCK_SIZE     => 512,
    MAGIC_START0   => 0x0A324655,
    MAGIC_START1   => 0x9E5D5157,
    MAGIC_END      => 0x0AB16F30,
    FLAG_NOT_MAIN  => 0x00000001,
    FLAG_CONTAINER => 0x00001000,
    MAX_PAYLOAD    => 476,
};

# the folder MakeCode's "Projects/" stands for on the brick
use constant PROJECTS_DIR => '../prjs/BrkProg_SAVE/';

# parse UF2 data; returns a list of {name, data} in the order of the file
sub parse {
    my ($class, $uf2) = @_;
    croak "Not a UF2 file: size is not a multiple of 512" if length($uf2) % BLOCK_SIZE;
    my (%files, @order);
    for (my $off = 0; $off < length $uf2; $off += BLOCK_SIZE) {
        my $b = substr($uf2, $off, BLOCK_SIZE);
        my ($m0, $m1, $flags, $addr, $size, $no, $count, $fsize) = unpack 'V8', $b;
        my $m2 = unpack 'V', substr($b, BLOCK_SIZE - 4, 4);
        croak "Bad UF2 magic in block " . $off / BLOCK_SIZE
            unless $m0 == MAGIC_START0 and $m1 == MAGIC_START1 and $m2 == MAGIC_END;
        next if $flags & FLAG_NOT_MAIN;
        croak "UF2 block " . $off / BLOCK_SIZE . " is not a file container block (not an EV3 UF2?)"
            unless $flags & FLAG_CONTAINER;
        croak "Bad UF2 payload size $size" if $size > MAX_PAYLOAD;
        my ($name) = substr($b, 32 + $size) =~ /^([^\0]+)/
            or croak "UF2 block " . $off / BLOCK_SIZE . " has no file name";
        croak "Unsafe file name in UF2: $name" if $name =~ m{(?:^|/)\.\.(?:/|$)} or $name =~ m{^/};
        my $f = $files{$name} //= do { push @order, $name; {name => $name, size => $fsize, data => ''} };
        $f->{data} .= "\0" x ($addr + $size - length $f->{data}) if length $f->{data} < $addr + $size;
        substr($f->{data}, $addr, $size) = substr($b, 32, $size);
    }
    for my $f (values %files) {
        # the last block may be padded beyond the file size
        $f->{data} .= "\0" x ($f->{size} - length $f->{data}) if length $f->{data} < $f->{size};
        substr($f->{data}, $f->{size}) = '';
        delete $f->{size};
    }
    return map { $files{$_} } @order;
}

sub read_file {
    my ($class, $path) = @_;
    open(my $fh, '<:raw', $path) or croak "Error reading $path: $!";
    my $data = do { local $/; <$fh> };
    close $fh;
    return $class->parse($data);
}

# where a file from the UF2 goes on the brick
sub remote_path {
    my ($class, $name) = @_;
    (my $rest = $name) =~ s{^Projects/}{} or return '../prjs/' . $name;
    return PROJECTS_DIR . $rest;
}

1;
