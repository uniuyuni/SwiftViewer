use strict;
use warnings;
use Encode qw(decode encode);
use Image::ExifTool qw(GetTagName);
use JSON::PP;

# Match the app's structured CLI output for the requested tags.
my $reader = Image::ExifTool->new;
$reader->Options(Struct => 1, List => 1);
my @tags = map { s/^-//r } @ARGV;
my $json = JSON::PP->new->utf8;
binmode STDIN, ':raw';
binmode STDOUT, ':raw';

sub json_value {
    my ($value) = @_;
    return [map { json_value($_) } @$value] if ref $value eq 'ARRAY';
    return {map { $_ => json_value($value->{$_}) } keys %$value} if ref $value eq 'HASH';
    return $value if !defined $value || ref $value;
    return JSON::PP::true if $value =~ /^true\z/i;
    return JSON::PP::false if $value =~ /^false\z/i;
    # Keep identifiers whose leading zeros are significant as text.
    return 0 + $value if $value =~ /^-?(?:\d|[1-9]\d{1,14})(?:\.\d{1,16})?(?:e[-+]?\d{1,3})?\z/ai;
    return utf8::is_utf8($value) ? $value : decode('UTF-8', $value);
}

while (my $line = <STDIN>) {
    my $path = $json->decode($line);
    my $info = $reader->ImageInfo(encode('UTF-8', $path), @tags);
    my %row = (SourceFile => $path);
    for my $key ($reader->GetFoundTags()) {
        next if $key =~ /^(.*?) ?\(/ && defined $info->{$1};
        my $name = GetTagName($key);
        next if exists $row{$name} || !defined $info->{$key};
        $row{$name} = json_value($info->{$key});
    }
    print $json->encode(\%row), "\n";
}
