#!/usr/bin/perl
# nagios: -epn

# Run check_ssh, then alert if the server offers any password based login.
# No password or key is sent: the server lists the accepted methods when the "none" method is refused.

use strict;
use warnings;
use Getopt::Std;
use Capture::Tiny qw(capture_merged);

sub VERSION_MESSAGE {#{{{
	print "$0 v0.1\n";
}#}}}

sub HELP_MESSAGE {#{{{
	print "Usage: $0 [OPTIONS...]\n";
	print "\n";
	print "-h    this help\n";
	print "-H    host\n";
	print "-p    port, default: 22\n";
	print "-u    ask the login methods of this user, default: root\n";
}#}}}

sub run {#{{{
	my @cmd = @_;

	my ($output, $status) = capture_merged { system(@cmd) };

	# not started or killed by a signal
	my $rv = ( $status == -1 || $status & 127 ) ? 3 : $status >> 8;

	return ($rv, $output);
}#}}}

sub get_login_methods {#{{{
	my $host = shift;
	my $port = shift;
	my $user = shift;

	# Old algorithms are enabled to check old devices too, this is safe because no secret is sent.
	my ($rv, $output) = run(
		'timeout', '20',
		'ssh', '-F', '/dev/null', '-n', '-T',
		'-o', 'BatchMode=yes',
		'-o', 'PreferredAuthentications=none',
		'-o', 'StrictHostKeyChecking=no',
		'-o', 'UserKnownHostsFile=/dev/null',
		'-o', 'ConnectTimeout=10',
		'-o', 'KexAlgorithms=+diffie-hellman-group14-sha1,diffie-hellman-group1-sha1',
		'-o', 'HostKeyAlgorithms=+ssh-rsa',
		'-o', 'Ciphers=+aes128-cbc,aes256-cbc,3des-cbc',
		'-p', $port, '-l', $user, '--', $host, 'exit',
	);

	# The last match is used, because the login banner of the server is printed before it.
	my @denied = $output =~ /^\Q$user\E\@.*: Permission denied \((.*)\)\./mg;
	return { methods => [ split(',', $denied[-1]) ] } if @denied;

	return { error => 'timeout' } if $rv == 124;

	if ( $rv == 255 ) {
		my @lines = grep { /\S/ } split(/[\r\n]+/, $output);
		my $error = @lines ? $lines[-1] : 'unknown error';
		$error =~ s/\|//g;
		return { error => $error };
	}

	return { no_auth => 1 };
}#}}}

sub main {#{{{

	my $options = {};
	$Getopt::Std::STANDARD_HELP_VERSION = 1;
	my $valid = getopts('hH:p:u:', $options);

	my $host = $options->{H};
	my $port = $options->{p} || 22;
	# An existing user is the default, because unknown users in the log of the server can trigger fail2ban.
	my $user = $options->{u} || 'root';

	if ( !$valid || $options->{h} || !$host ) {
		HELP_MESSAGE();
		return 3;
	}

	my ($rv, $output) = run('/usr/lib/nagios/plugins/check_ssh', '-p', $port, $host);
	if ( $rv != 0 ) {
		print $output;
		return $rv;
	}

	# "SSH OK - <server version> | <perfdata>"
	my ($server, $perfdata) = $output =~ /^(?:SSH OK - )?(.*?)\s*(\|.*)?$/m;
	my $info = $server . ( $perfdata ? " $perfdata" : '' );

	my $login = get_login_methods($host, $port, $user);

	if ( $login->{error} ) {
		print "SSH UNKNOWN - cannot get the login methods: $login->{error} - $info\n";
		return 3;
	}

	if ( $login->{no_auth} ) {
		print "SSH CRITICAL - login is possible without authentication - $info\n";
		return 2;
	}

	my $methods = join(',', @{$login->{methods}});

	# keyboard-interactive is a password prompt too, usually through PAM
	if ( grep { $_ eq 'password' || $_ eq 'keyboard-interactive' } @{$login->{methods}} ) {
		print "SSH CRITICAL - password login is enabled ($methods) - $info\n";
		return 2;
	}

	print "SSH OK - password login is disabled ($methods) - $info\n";
	return 0;
}#}}}

exit main(@ARGV);
