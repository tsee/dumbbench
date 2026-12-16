package Dumbbench::Result;
use strict;
use warnings;
use Carp ();

use Number::WithError;
use parent 'Number::WithError';

use Class::XSAccessor {
  getters => {
    nsamples => '_dbr_nsamples',
  },
};

sub new {
  my $proto = shift;
  my $class = ref($proto) || $proto;

  my $self;
  if (not grep { defined($_) && $_ eq 'timing' } @_) {
    push @_, 0 if @_ == 1;
    $self = $proto->SUPER::new(@_);
    $self->{_dbr_nsamples} = $proto->nsamples;
    if (ref($proto) && ref($proto->{_dbr_v2}) eq 'HASH') {
      $self->{_dbr_v2} = $proto->{_dbr_v2};
    }
    return $self;
  }

  my %opt = @_;
  if (not defined $opt{timing} or not defined $opt{uncertainty}
      or not defined $opt{nsamples}) {
    Carp::croak("Need 'timing', 'uncertainty', and 'nsamples' parameters");
  }
  $self = $class->SUPER::new($opt{timing}, $opt{uncertainty});
  $self->{_dbr_nsamples} = $opt{nsamples};
  if (ref($opt{v2}) eq 'HASH') {
    $self->{_dbr_v2} = $opt{v2};
  }

  return $self;
}

sub _v2 {
  my $self = shift;
  return $self->{_dbr_v2} || {};
}

sub raw_samples {
  my $self = shift;
  return $self->_v2->{raw_samples} || [];
}

sub sample_count {
  my $self = shift;
  my $v2 = $self->_v2;
  return defined($v2->{sample_count}) ? $v2->{sample_count} : $self->nsamples;
}

sub median {
  my $self = shift;
  my $v2 = $self->_v2;
  return defined($v2->{median}) ? $v2->{median} : $self->raw_number;
}

sub mean {
  my $self = shift;
  my $v2 = $self->_v2;
  return defined($v2->{mean}) ? $v2->{mean} : $self->raw_number;
}

sub trimmed_mean {
  my $self = shift;
  my $v2 = $self->_v2;
  return defined($v2->{trimmed_mean}) ? $v2->{trimmed_mean} : $self->raw_number;
}

sub ci {
  my $self = shift;
  my $v2 = $self->_v2;
  if ($v2->{ci}) {
    return $v2->{ci};
  }
  my $est = $self->raw_number;
  my $err = $self->raw_error->[0];
  return {
    estimate   => $est,
    ci_low     => $est - $err,
    ci_high    => $est + $err,
    confidence => 0.95,
    method     => 'legacy',
  };
}

sub quantiles {
  my $self = shift;
  return $self->_v2->{quantiles} || {};
}

sub outliers {
  my $self = shift;
  return $self->_v2->{outliers} || {};
}

sub autocorr {
  my $self = shift;
  return $self->_v2->{autocorr};
}

sub multimodality {
  my $self = shift;
  return $self->_v2->{multimodality};
}

sub batch_fit {
  my $self = shift;
  return $self->_v2->{batch_fit};
}

sub cpu_info {
  my $self = shift;
  return $self->_v2->{cpu};
}

sub cpu_time {
  my $c = shift->cpu_info;
  return $c ? $c->{cpu_time} : undef;
}

sub user_time {
  my $c = shift->cpu_info;
  return $c ? $c->{user_time} : undef;
}

sub sys_time {
  my $c = shift->cpu_info;
  return $c ? $c->{sys_time} : undef;
}

sub cpu_ratio {
  my $c = shift->cpu_info;
  return $c ? $c->{cpu_ratio} : undef;
}

sub warnings {
  my $self = shift;
  return $self->_v2->{warnings} || [];
}

sub as_number_with_error {
  my $self = shift;
  return Number::WithError->new($self->raw_number, $self->raw_error->[0]);
}

sub to_hashref {
  my $self = shift;
  my $ci = $self->ci;
  my $h = {
    summary => {
      estimator => $self->_v2->{estimator} || 'median',
      estimate  => $ci->{estimate},
      ci_low    => $ci->{ci_low},
      ci_high   => $ci->{ci_high},
      ci_method => $ci->{method},
      quantiles => $self->quantiles,
    },
    diagnostics => {
      outliers      => $self->outliers,
      lag1_autocorr => $self->autocorr,
      multimodal    => ($self->multimodality && $self->multimodality->{is_multimodal}) ? 1 : 0,
      warnings      => $self->warnings,
    },
    raw_samples => $self->raw_samples,
  };
  if ($self->batch_fit) {
    $h->{batch_fit} = $self->batch_fit;
  }
  if ($self->cpu_info) {
    $h->{cpu} = $self->cpu_info;
  }
  return $h;
}

1;

__END__

=head1 NAME

Dumbbench::Result - Benchmark result with Number::WithError compatibility and rich statistics

=head1 SYNOPSIS

  my $res = $inst->result;
  print "$res\n";                 # Number::WithError formatting
  my $sec = $res->raw_number;     # numeric value in seconds

  my $ci  = $res->ci;             # { estimate, ci_low, ci_high, confidence, method }
  my $q   = $res->quantiles;      # { p05, p25, p50, p75, p95, p99 }
  my $out = $res->outliers;       # Tukey fence counts
  my $h   = $res->to_hashref;

=head1 DESCRIPTION

C<Dumbbench::Result> subclasses L<Number::WithError> so existing numeric,
stringification, and arithmetic error-propagation callers continue to work
seamlessly, while exposing rich non-parametric statistics and diagnostics on
0.600+ runs.

=head1 METHODS

=over 4

=item B<nsamples> / B<sample_count> / B<raw_samples>

Sample counts and raw per-iteration timing arrayref.

=item B<median> / B<mean> / B<trimmed_mean>

Location estimates computed from the raw samples.

=item B<ci>

Confidence interval hashref: C<estimate>, C<ci_low>, C<ci_high>,
C<confidence>, and C<method> (e.g., C<exact>, C<bca>, or
C<bca_fallback_percentile>).

=item B<quantiles>

Hashref with C<p05>, C<p25>, C<p50>, C<p75>, C<p95>, and C<p99>.

=item B<outliers> / B<autocorr> / B<multimodality> / B<batch_fit> / B<warnings>

Diagnostic structures and plain-English warning messages.

=item B<cpu_time> / B<user_time> / B<sys_time> / B<cpu_ratio> / B<cpu_info>

Aggregate CPU accounting metrics (seconds and CPU/wall utilization ratio)
when available on the host OS.

=item B<as_number_with_error> / B<to_hashref>

Returns a plain L<Number::WithError> copy or a serializable summary hashref.

=back

=head1 ALGORITHMS AND REFERENCES

C<Dumbbench::Result> subclasses L<Number::WithError> for Gaussian error
propagation and exposes non-parametric bootstrap/exact confidence intervals,
Hyndman-Fan Type 7 quantiles, Tukey outlier counts, lag-1 autocorrelation,
and regression diagnostics. See L<Dumbbench/ALGORITHMS AND REFERENCES> and
L<Statistics::CaseResampling/ALGORITHMS AND REFERENCES>.

=cut
