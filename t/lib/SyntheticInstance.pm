package SyntheticInstance;
use strict;
use warnings;
use Carp ();

use Dumbbench::Instance;
use parent 'Dumbbench::Instance';

sub new {
  my $class = shift;
  my %args = @_;
  my $self = $class->SUPER::new(%args);
  $self->{run_timings}   = defined $args{run_timings} ? $args{run_timings} : [0.1];
  $self->{dry_timings}   = defined $args{dry_timings} ? $args{dry_timings} : [0.01];
  $self->{_run_idx}      = 0;
  $self->{_dry_idx}      = 0;
  $self->{run_count}     = 0;
  $self->{dry_run_count} = 0;
  return $self;
}

sub run_count     { return $_[0]->{run_count}; }
sub dry_run_count { return $_[0]->{dry_run_count}; }

sub clone {
  my $self = shift;
  my $clone = $self->SUPER::clone(@_);
  $clone->{run_timings} = (ref($self->{run_timings}) eq 'ARRAY')
    ? [@{$self->{run_timings}}]
    : $self->{run_timings};
  $clone->{dry_timings} = (ref($self->{dry_timings}) eq 'ARRAY')
    ? [@{$self->{dry_timings}}]
    : $self->{dry_timings};
  $clone->{_run_idx}      = 0;
  $clone->{_dry_idx}      = 0;
  $clone->{run_count}     = 0;
  $clone->{dry_run_count} = 0;
  return $clone;
}

sub single_run {
  my $self = shift;
  my $idx = $self->{_run_idx}++;
  $self->{run_count}++;
  my $src = $self->{run_timings};
  if (ref($src) eq 'CODE') {
    return $src->($idx);
  }
  elsif (ref($src) eq 'ARRAY' && @$src) {
    return $src->[$idx % scalar(@$src)];
  }
  Carp::croak("SyntheticInstance requires non-empty arrayref or coderef for run_timings");
}

sub single_dry_run {
  my $self = shift;
  my $idx = $self->{_dry_idx}++;
  $self->{dry_run_count}++;
  my $src = $self->{dry_timings};
  if (ref($src) eq 'CODE') {
    return $src->($idx);
  }
  elsif (ref($src) eq 'ARRAY' && @$src) {
    return $src->[$idx % scalar(@$src)];
  }
  Carp::croak("SyntheticInstance requires non-empty arrayref or coderef for dry_timings");
}

1;
