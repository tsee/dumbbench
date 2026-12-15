package TryPackage;
use strict;
use warnings;

# Usage:
#   dumbbench -Iexamples --package=TryPackage --samples=40 --summary

sub get_subs_to_benchmark {
	# Other optional groups in this module:
	#   qw(sleep1 sleep2 sleep3)
	#   qw(file_find file_find_rule path_class_iterator ...)
	return qw(
		preincrement
		postincrement
		addition
	);
}

# http://rjbs.manxome.org/rubric/entry/1981

sub sleep1 { sleep 1 }
sub sleep2 { sleep 2 }
sub sleep3 { sleep 3 }

my $i = 0;

sub preincrement {
	++$i;
}

sub postincrement {
	$i++;
}

sub addition {
	$i += 1;
}
	
sub file_find {
	require File::Find;
	}
	
sub file_find_rule {
	require File::Find::Rule;
	}

sub path_class_iterator {
	require Path::Class::Iterator;
	}

sub path_iterator_rule {
	require Path::Iterator::Rule;
	}

sub path_class_rule {
	require Path::Class::Rule;
	}
	
sub file_find_parallel {
	require File::Find::Parallel;
	}

sub file_find_node {
	require File::Find::Node;
	}

sub file_next {
	require File::Next;
	}

sub file_find_iterator {
	require File::Find::Iterator;
	}
1;
