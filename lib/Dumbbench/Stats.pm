package Dumbbench::Stats;
use strict;
use warnings;
use List::Util ();
use Statistics::CaseResampling ();

use Class::XSAccessor {
  constructor => 'new',
  accessors => [qw/data name/],
};

# Note: This is entirely unoptimized. There is a lot of unnecessary
#       stuff going on. This is to allow the user to modify the data
#       set in flight. If this comes back to haunt us at some point,
#       we can still optimize, but at this point, convenience still wins.

sub sorted_data {
  my $self = shift;
  my $sorted = [sort { $a <=> $b } @{$self->data}];
  return $sorted;
}

sub first_quartile { Statistics::CaseResampling::first_quartile($_[0]->data) }
sub second_quartile { return $_[0]->median }
sub third_quartile { Statistics::CaseResampling::third_quartile($_[0]->data) }


sub n { scalar(@{$_[0]->data}) }

sub sum {
  my $self = shift;
  return List::Util::sum(@{$self->data});
}

sub min {
  my $self = shift;
  return List::Util::min(@{$self->data});
}

sub max {
  my $self = shift;
  return List::Util::max(@{$self->data});
}

sub mean {
  my $self = shift;
  return $self->sum / $self->n;
}

sub median { Statistics::CaseResampling::median($_[0]->data) } # O(n)!

sub median_confidence_limits {
  my $self = shift;
  my $nsigma = shift;
  my $alpha = Statistics::CaseResampling::nsigma_to_alpha($nsigma);
  # note: The 1000 here is kind of a lower limit for reasonable accuracy.
  #       But if the data set is small, that's more significant. If the data
  #       set is VERY large, then running much more than 1k resamplings
  #       is VERY expensive. So 1k is probably a reasonable default.
  return Statistics::CaseResampling::median_simple_confidence_limits($self->data, 1-$alpha, 1000)
}

sub mad {
  my $self = shift;
  my $median = $self->median;
  my @val = map {abs($_ - $median)} @{$self->data};
  return ref($self)->new(data => \@val)->median;
}

sub mad_dev {
  my $self = shift;
  return $self->mad()*1.4826;
}

sub std_dev {
  my $self = shift;
  my $data = $self->data;
  my $mean = $self->mean;
  my $var = 0;
  $var += ($_-$mean)**2 for @$data;
  $var /= @$data - 1;
  return sqrt($var);
}

sub filter_outliers {
  my $self = shift;
  my %opt = @_;
  my $var_measure = $opt{variability_measure} || 'mad';
  my $n_sigma = $opt{nsigma_outliers};

  # If outlier rejection is turned off...
  if (not $n_sigma) {
    return ($self->data, []);
  }
  elsif ($n_sigma < 0) {
    Carp::croak("A negative value for the number of 'sigmas' makes no sense");
  }

  my $data = $self->data;

  my $median = $self->median;
  my $variability = $self->$var_measure;
  my @good;
  my @outliers;
  foreach my $x (@$data) {
    if (abs($x-$median) <= $variability*$n_sigma) {
      push @good, $x;
    }
    else {
      push @outliers, $x;
    }
  }

  return(\@good, \@outliers);
}


1;

__END__

=head1 NAME

Dumbbench::Stats - Statistical helpers and C/XS diagnostics for Dumbbench

=head1 SYNOPSIS

  use Dumbbench::Stats;

  my $fit = Dumbbench::Stats::theil_sen_fit(\@x, \@y);
  my $out = Dumbbench::Stats::classify_outliers(\@samples);
  my ($u, $p) = Dumbbench::Stats::mann_whitney_u(\@a, \@b);

=head1 DESCRIPTION

Provides both the legacy OO statistics helper (C<new>, C<mean>, C<median>,
C<mad>, C<mad_dev>, C<std_dev>, C<first_quartile>, C<third_quartile>,
C<filter_outliers>, etc.) and C/XS diagnostic routines used by L<Dumbbench>.

=head1 XS DIAGNOSTIC FUNCTIONS

=over 4

=item B<ols_fit(\@x, \@y)> / B<theil_sen_fit(\@x, \@y)>

Linear regression returning C<< { slope, intercept, r_squared, max_rel_residual, max_rel_per_iter_residual } >>.

=item B<classify_outliers(\@samples)>

Tukey fence outlier classification (C<low_severe>, C<low_mild>, C<high_mild>,
C<high_severe>, C<total_outliers>, C<total_pct>, C<q1>, C<median>, C<q3>, C<iqr>).

=item B<lag1_autocorr(\@samples)>

Sample lag-1 autocorrelation (or C<undef> when C<< n < 3 >> or variance is 0).

=item B<multimodality_check(\@samples)>

Sarle's bimodality coefficient check returning C<< { bimodality_coeff, is_multimodal } >>.

=item B<mann_whitney_u(\@a, \@b)>

Two-sided tie-corrected Mann-Whitney U test returning C<($u_stat, $p_value)>.

=back

=head1 ALGORITHMS AND REFERENCES

Provides C/XS implementations of Ordinary Least Squares (C<ols_fit>),
Theil-Sen robust regression (C<theil_sen_fit>), Tukey fence outlier
classification (C<classify_outliers>), lag-1 autocorrelation
(C<lag1_autocorr>), Sarle's bimodality check (C<multimodality_check>),
and tie-corrected Mann-Whitney U (C<mann_whitney_u>). See
L<Dumbbench/ALGORITHMS AND REFERENCES>.

=cut
