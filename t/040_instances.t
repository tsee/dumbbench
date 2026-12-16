use strict;
use warnings;
use Test::More tests => 24;
use Dumbbench;
use Dumbbench::Instance;
use Dumbbench::Instance::PerlSub;
use Dumbbench::Instance::PerlEval;
use Dumbbench::Instance::Cmd;

# 1. Base Dumbbench::Instance
{
  my $base = Dumbbench::Instance->new(name => 'base');
  isa_ok($base, 'Dumbbench::Instance');
  is($base->name, 'base', 'base name accessor');

  eval { $base->single_run };
  like($@, qr/Choose a subclass/, 'base single_run croaks');

  eval { $base->single_dry_run };
  like($@, qr/Choose a subclass/, 'base single_dry_run croaks');

  my @h1 = $base->timings_as_histogram;
  is(scalar(@h1), 0, 'timings_as_histogram returns empty list without SOOT');

  my @h2 = $base->dry_timings_as_histogram;
  is(scalar(@h2), 0, 'dry_timings_as_histogram returns empty list without SOOT');

  my $b = Dumbbench->new;
  eval { $b->box_plot };
  like($@, qr/SOOT/, 'box_plot dies cleanly mentioning SOOT when unavailable');
}

# 2. Dumbbench::Instance::PerlSub
{
  my $count = 0;
  my $dry_count = 0;
  my $sub = Dumbbench::Instance::PerlSub->new(
    name         => 'psub',
    code         => sub { $count++ },
    dry_run_code => sub { $dry_count++ },
  );
  isa_ok($sub, 'Dumbbench::Instance::PerlSub');

  $_ = 'keep_me';
  my $dt = $sub->single_run;
  is($_, 'keep_me', 'PerlSub single_run preserves $_');
  cmp_ok($dt, '>', 0, 'PerlSub single_run returns positive duration');
  cmp_ok($count, '>=', 1, 'PerlSub code executed');

  my $ddt = $sub->single_dry_run;
  cmp_ok($ddt, '>', 0, 'PerlSub single_dry_run returns positive duration');
  cmp_ok($dry_count, '>=', 1, 'PerlSub dry_run_code executed');

  my $sub_default_dry = Dumbbench::Instance::PerlSub->new(code => sub { 1 });
  cmp_ok($sub_default_dry->single_dry_run, '>', 0, 'PerlSub default dry_run works');
}

# 3. Dumbbench::Instance::PerlEval
{
  my $ev = Dumbbench::Instance::PerlEval->new(
    name         => 'peval',
    code         => '$main::_db_eval_test_x = 1 + 1',
    dry_run_code => '$main::_db_eval_test_dry = 1',
  );
  isa_ok($ev, 'Dumbbench::Instance::PerlEval');
  cmp_ok($ev->single_run, '>', 0, 'PerlEval single_run returns positive duration');
  cmp_ok($ev->single_dry_run, '>', 0, 'PerlEval single_dry_run returns positive duration');

  # Regression check for _Lexical::doeval shift() inside loop bug
  $main::_db_eval_cnt = 0;
  my $code = '++$main::_db_eval_cnt';
  Dumbbench::Instance::PerlEval::_Lexical::doeval(5, \$code);
  is($main::_db_eval_cnt, 5, 'PerlEval::_Lexical::doeval executes code on all N iterations');
}

# 4. Dumbbench::Instance::Cmd
{
  my $cmd = Dumbbench::Instance::Cmd->new(
    name            => 'pcmd',
    command         => [$^X, '-e', '1'],
    dry_run_command => [$^X, '-e', '1'],
  );
  isa_ok($cmd, 'Dumbbench::Instance::Cmd');
  cmp_ok($cmd->single_run, '>', 0, 'Cmd single_run (exec) returns positive duration');
  cmp_ok($cmd->single_dry_run, '>', 0, 'Cmd single_dry_run returns positive duration');

  my $clone = $cmd->clone;
  push @{$clone->command}, '-w';
  is(scalar(@{$cmd->command}), 3, 'Cmd clone deep-copies command arrayref');

  my $sh = Dumbbench::Instance::Cmd->new(
    name      => 'shell_cmd',
    command   => qq{"$^X" -e 1},
    use_shell => 1,
  );
  cmp_ok($sh->single_run, '>', 0, 'Cmd single_run (use_shell => 1) returns positive duration');

  # Check that Cmd.pm no longer uses Time::HiRes::time() in single_dry_run
  open my $fh, '<', 'lib/Dumbbench/Instance/Cmd.pm' or die "Cannot read Cmd.pm: $!";
  local $/;
  my $src = <$fh>;
  close $fh;
  $src =~ s/^__END__.*//ms;
  $src =~ s/^\s*#.*//mg;
  unlike($src, qr/Time::HiRes::time\(\)/, 'Cmd.pm does not use Time::HiRes::time()');
}
