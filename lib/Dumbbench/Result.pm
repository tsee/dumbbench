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
  return $h;
}

1;

__END__

=head1 NAME

Dumbbench::Result - Benchmark result with Number::WithError compatibility and rich statistics

=head1 ALGORITHMS AND REFERENCES

C<Dumbbench::Result> subclasses L<Number::WithError> for Gaussian error
propagation and exposes non-parametric bootstrap/exact confidence intervals,
Hyndman-Fan Type 7 quantiles, Tukey outlier counts, lag-1 autocorrelation,
and regression diagnostics. See L<Dumbbench/ALGORITHMS AND REFERENCES> and
L<Statistics::CaseResampling/ALGORITHMS AND REFERENCES>.

=cut
