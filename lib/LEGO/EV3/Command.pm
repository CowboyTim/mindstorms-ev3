package LEGO::EV3::Command;

# Builder for EV3 direct commands: encodes opcodes and parameters in the
# lms2012 bytecode format and tracks the global (reply) and local variable
# space that the command needs, so the reply can be decoded afterwards.

use strict; use warnings;

use Carp qw(croak);
use Exporter qw(import);

our @EXPORT_OK = qw(LC0 LC1 LC2 LC4 LC LCS LV0 LV1 LV2 LV4 GV0 GV1 GV2 GV4);
our %EXPORT_TAGS = (all => \@EXPORT_OK);

use constant MAX_GLOBALS => 1023;
use constant MAX_LOCALS  => 63;

# an already encoded parameter, so it is not taken for an integer
sub _raw { my $b = shift; return bless \$b, 'LEGO::EV3::Param' }

# constants: LC0 holds -31..31 in the byte itself, LC1/2/4 follow with 1/2/4 bytes
sub LC0 { my ($v) = @_; croak "LC0 out of range: $v" if $v < -31 or $v > 31; return _raw(pack 'C', $v & 0x3F) }
sub LC1 { my ($v) = @_; croak "LC1 out of range: $v" if $v < -128 or $v > 255; return _raw(pack 'Cc', 0x81, $v > 127 ? $v - 256 : $v) }
sub LC2 { my ($v) = @_; croak "LC2 out of range: $v" if $v < -32768 or $v > 65535; return _raw(pack 'Cs<', 0x82, $v > 32767 ? $v - 65536 : $v) }
sub LC4 { my ($v) = @_; return _raw(pack 'Cl<', 0x83, $v > 2147483647 ? $v - 4294967296 : $v) }

# the shortest constant encoding for $v
sub LC {
    my ($v) = @_;
    croak "Not an integer: " . ($v // 'undef') unless defined $v and $v =~ /^-?\d+$/;
    return LC0($v) if $v >= -31   and $v <= 31;
    return LC1($v) if $v >= -128  and $v <= 127;
    return LC2($v) if $v >= -32768 and $v <= 32767;
    return LC4($v);
}

# zero terminated string constant
sub LCS {
    my ($s) = @_;
    croak "String contains a NUL byte" if $s =~ /\0/;
    return _raw("\x84" . $s . "\0");
}

# local and global variables: short form holds index 0..31, long forms follow
sub LV0 { my ($i) = @_; croak "LV0 out of range: $i" if $i < 0 or $i > 31; return _raw(pack 'C', 0x40 | $i) }
sub LV1 { return _raw(pack 'CC',  0xC1, $_[0]) }
sub LV2 { return _raw(pack 'Cv',  0xC2, $_[0]) }
sub LV4 { return _raw(pack 'CV',  0xC3, $_[0]) }
sub GV0 { my ($i) = @_; croak "GV0 out of range: $i" if $i < 0 or $i > 31; return _raw(pack 'C', 0x60 | $i) }
sub GV1 { return _raw(pack 'CC',  0xE1, $_[0]) }
sub GV2 { return _raw(pack 'Cv',  0xE2, $_[0]) }
sub GV4 { return _raw(pack 'CV',  0xE3, $_[0]) }

sub _GV { my ($i) = @_; return $i <= 31 ? GV0($i) : $i <= 255 ? GV1($i) : GV2($i) }
sub _LV { my ($i) = @_; return $i <= 31 ? LV0($i) : $i <= 255 ? LV1($i) : LV2($i) }

# value types in the global space: size and how to unpack them
my %TYPES = (
    int8   => [1, 'c'],
    uint8  => [1, 'C'],
    int16  => [2, 's<'],
    int32  => [4, 'l<'],
    float  => [4, 'f<'],
);

sub new {
    my ($class) = @_;
    return bless {code => '', globals => 0, locals => 0, layout => []}, $class;
}

# append one opcode with its parameters; plain integers become constants
sub op {
    my ($self, $opcode, @params) = @_;
    my $code = pack 'C', $opcode;
    for my $p (@params) {
        if (ref $p eq 'LEGO::EV3::Param') {
            $code .= $$p;
        } else {
            $code .= ${LC($p)};
        }
    }
    $self->{code} .= $code;
    return $self;
}

sub _alloc_global {
    my ($self, $size, $align) = @_;
    my $off = $self->{globals};
    $off += $align - $off % $align if $align > 1 and $off % $align;
    croak "Global space exhausted" if $off + $size > MAX_GLOBALS;
    $self->{globals} = $off + $size;
    return $off;
}

# reserve a global reply value of a type (int8, uint8, int16, int32, float);
# returns the parameter to pass to op() as the destination
sub reply {
    my ($self, $type, $name) = @_;
    my $t = $TYPES{$type} or croak "Unknown reply type: $type";
    my $off = $self->_alloc_global($t->[0], $t->[0]);
    push @{$self->{layout}}, {name => $name, offset => $off, size => $t->[0], unpack => $t->[1]};
    return _GV($off);
}

# reserve a global string of $len bytes (including the terminating NUL)
sub reply_string {
    my ($self, $len, $name) = @_;
    croak "String length must be 1..255" if $len < 1 or $len > 255;
    my $off = $self->_alloc_global($len, 1);
    push @{$self->{layout}}, {name => $name, offset => $off, size => $len, string => 1};
    return _GV($off);
}

# reserve a global byte array of $len bytes, returned as a list of integers
sub reply_bytes {
    my ($self, $len, $name) = @_;
    my $off = $self->_alloc_global($len, 1);
    push @{$self->{layout}}, {name => $name, offset => $off, size => $len, bytes => 1};
    return _GV($off);
}

# reserve local scratch space, for values passed between opcodes
sub scratch {
    my ($self, $size) = @_;
    my $off = $self->{locals};
    $off += 4 - $off % 4 if $off % 4;
    croak "Local space exhausted" if $off + $size > MAX_LOCALS;
    $self->{locals} = $off + $size;
    return _LV($off);
}

sub code       { return $_[0]{code} }
sub globals    { return $_[0]{globals} }
sub locals     { return $_[0]{locals} }
sub has_reply  { return scalar @{$_[0]{layout}} }

# the 2 byte variable allocation that follows the command type
sub header_alloc {
    my ($self) = @_;
    my ($g, $l) = ($self->{globals}, $self->{locals});
    return pack 'CC', $g & 0xFF, (($l << 2) | ($g >> 8)) & 0xFF;
}

# decode the global space of a reply into the reserved values, in order
sub decode {
    my ($self, $data) = @_;
    my @out;
    for my $f (@{$self->{layout}}) {
        my $chunk = substr($data // '', $f->{offset}, $f->{size}) // '';
        croak "Reply too short" if length($chunk) < $f->{size};
        if ($f->{string}) {
            $chunk =~ s/\0.*\z//s;
            push @out, $chunk;
        } elsif ($f->{bytes}) {
            push @out, [unpack 'C*', $chunk];
        } else {
            push @out, unpack($f->{unpack}, $chunk);
        }
    }
    return @out;
}

1;
