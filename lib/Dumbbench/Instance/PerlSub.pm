package # hide from PAUSE
  Dumbbench::Instance::PerlSub::_Lexical;
# clean lexical scope
sub runsub {
  my $n = shift;
  my $code = shift;
  local $_;
  for (1..$n) {
    $code->();
  }
}

package Dumbbench::Instance::PerlSub;
use strict;
use warnings;
use Carp ();

use Dumbbench::Instance;
use parent 'Dumbbench::Instance';

use Class::XSAccessor {
  getters => [qw(
    code
    dry_run_code
  )],
  accessors => [qw(
    use_xs_loop
    _n_loop_timings
    _n_dry_loop_timings
  )],
};

use constant TOO_SMALL => 1.e-4;

=encoding utf8

=head1 NAME

Dumbbench::Instance::PerlSub - Benchmarks a Perl code reference

=head1 SYNOPSIS

  use Dumbbench;

  my $bench = Dumbbench->new(
    target_rel_precision => 0.005, # seek ~0.5%
    initial_runs         => 20,    # the higher the more reliable
  );
  $bench->add_instances(
    Dumbbench::Instance::PerlSub->new(name => 'mauve', code => sub {...}),
    # ... more things to benchmark ...
  );
  $bench->run();
  # ...

=head1 DESCRIPTION

This class inherits from L<Dumbbench::Instance> and implements
benchmarking of Perl code references.

=head1 METHODS

=head2 new

Constructor that takes named arguments.

In addition to the properties of the base class, the
C<Dumbbench::Instance::PerlSub> constructor requires a
C<code> parameter. The C<code> needs to be subroutine reference.

Optionally, you can provide a C<dry_run_code> option.
It has the same structure and purpose as the C<code>
option, but it is used for the dry-runs. By default, an empty sub
is used for this, so it's unlikely you will need the dry-run
unless you want to strip out some particular overhead.

=head2 code

Returns the subroutine reference that was set during construction.

=head2 dry_run_code

Returns the dry-run subroutine reference that was set during construction.

=head2 use_xs_loop

Accessor controlling whether C<run_batch()> uses the XS C<call_sv> timing loop
(default C<1>) or the pure-Perl loop (C<0>).

=head2 run_batch($n, $dry) / calibrate_batch(\%opts)

Executes C<$n> iterations in a single timed batch or calibrates the minimum
batch size and verifies linear scaling via L<Dumbbench::Stats/theil_sen_fit>.

=cut

# Note: We don't need to override clone() since we don't have composite attributes
# Note2: Can't (reliably) clone code refs anyway :(

sub single_run {
  my $self = shift;
  return $self->_run(0);
}

sub single_dry_run {
  my $self = shift;
  return $self->_run(1);
}

sub run_batch {
  my ($self, $n, $dry) = @_;
  my $code_acc = $dry ? 'dry_run_code' : 'code';
  my $code = $self->$code_acc;
  $code = sub {} if not ref($code) or not ref($code) eq 'CODE';
  $n = 1 if !$n || $n < 1;

  my $use_xs = defined($self->{use_xs_loop}) ? $self->{use_xs_loop} : 1;
  if ($use_xs) {
    return Dumbbench::_xs_time_sub($code, $n);
  }
  my $start = Dumbbench::_xs_clock_now();
  Dumbbench::Instance::PerlSub::_Lexical::runsub($n, $code);
  my $end = Dumbbench::_xs_clock_now();
  return $end - $start;
}

sub calibrate_batch {
  my ($self, $opts) = @_;
  $opts ||= {};
  my $res_sec = Dumbbench::_xs_clock_resolution_ns() * 1e-9;
  my $target_min = $res_sec * 1000.0;
  $target_min = 5e-4 if $target_min < 5e-4;
  $target_min = 2e-3 if $target_min > 2e-3;

  my $n_min = 1;
  while ($n_min < 16777216) {
    my $dt = $self->run_batch($n_min, 0);
    last if $dt >= $target_min;
    $n_min *= 2;
  }

  if ($n_min == 1) {
    my $fit = {
      method                    => 'direct',
      batch_size                => 1,
      slope                     => undef,
      intercept                 => 0,
      r_squared                 => 1.0,
      max_rel_per_iter_residual => 0.0,
      linear_ok                 => 1,
    };
    $self->_n_loop_timings(1);
    $self->batch_fit($fit);
    return $fit;
  }

  my @mults = (1, 3, 2, 5, 4);
  my %samples_by_mult = map { $_ => [] } @mults;
  for (1 .. 3) {
    for my $m (@mults) {
      push @{$samples_by_mult{$m}}, $self->run_batch($n_min * $m, 0);
    }
  }
  my (@xs, @ys);
  for my $m (@mults) {
    my @sorted = sort { $a <=> $b } @{$samples_by_mult{$m}};
    push @xs, $n_min * $m;
    push @ys, $sorted[1];
  }

  require Dumbbench::Stats;
  my $ts = Dumbbench::Stats::theil_sen_fit(\@xs, \@ys);
  my $linear_ok = ($ts->{r_squared} >= 0.95 && $ts->{max_rel_per_iter_residual} <= 0.15) ? 1 : 0;

  my $fit = {
    method                    => 'theil_sen',
    batch_size                => $n_min,
    slope                     => $ts->{slope},
    intercept                 => $ts->{intercept},
    r_squared                 => $ts->{r_squared},
    max_rel_per_iter_residual => $ts->{max_rel_per_iter_residual},
    linear_ok                 => $linear_ok,
  };
  $self->_n_loop_timings($n_min);
  $self->batch_fit($fit);
  return $fit;
}

sub _run {
  my $self = shift;
  my $dry = shift;
  my $n_loop_acc = $dry ? '_n_dry_loop_timings' : '_n_loop_timings';

  my $duration;
  my $n = $self->$n_loop_acc || 1;
  while (1) {
    $duration = $self->run_batch($n, $dry);
    if ($duration > TOO_SMALL) {
      last;
    }
    $n *= 2;
  }
  $self->$n_loop_acc($n);

  return $duration / $n;
}



1;


__END__

=head1 SEE ALSO

L<Dumbbench>, L<Dumbbench::Instance>,
L<Dumbbench::Instance::PerlEval>,
L<Dumbbench::Instance::Cmd>, L<Dumbbench::Result>

L<Benchmark>

L<Number::WithError> does the Gaussian error propagation.

L<SOOT> can optionally generate histograms from the
timing distributions.

L<http://en.wikipedia.org/wiki/Median_absolute_deviation>

=head1 AUTHOR

Steffen Mueller, E<lt>smueller@cpan.orgE<gt>

=head1 COPYRIGHT AND LICENSE

Copyright (C) 2010 by Steffen Mueller

This library is free software; you can redistribute it and/or modify
it under the same terms as Perl itself, either Perl version 5.8.1 or,
at your option, any later version of Perl 5 you may have available.

=cut
