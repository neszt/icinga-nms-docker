#!/usr/bin/perl

#
# Icinga 2 config generator
#
# Usage: nag2icinga2.pl config|roles
#
# config: Icinga 2 objects from nag.xml. The commands and the time periods are converted from the
#         Icinga 1 object files, so both versions execute exactly the same checks.
# roles:  Icinga Web 2 roles.ini with the same access rules as the Icinga 1 web interface
#
# The semantics intentionally follow nagconf.pl and the Icinga 1 defaults, keep them in sync.
#

use strict;
use warnings;
use Encode;
use XML::Simple;
$XML::Simple::PREFERRED_PARSER = 'XML::Parser';

my $map = {};
my $commands = {};
my $timeperiods = {};
my $users = {};
my $user_macros = {};
my $check_ping_cmd = $ENV{ICINGA_FORCE_PING4} ? 'check_ping_4' : 'check_ping';
my $check_host_alive_cmd = $ENV{ICINGA_FORCE_PING4} ? 'check-host-alive_4' : 'check-host-alive';

my $resource_file = '/etc/icinga/resource.cfg';
my @icinga1_files = (
	'/etc/icinga/commands.cfg',
	glob('/etc/nagios-plugins/config/*.cfg'),
	# The generated and the packaged contact files contain no command or timeperiod
	grep { !m{/(nagios_generated|contacts_icinga)\.cfg$} } glob('/etc/icinga/objects/*.cfg'),
);

# Icinga 1 macros available for every command
my $common_macros = {
	HOSTNAME => '$host.name$',
	HOSTALIAS => '$host.display_name$',
	HOSTDISPLAYNAME => '$host.display_name$',
	HOSTADDRESS => '$host.address$',
	HOSTSTATE => '$host.state$',
	HOSTSTATEID => '$host.state_id$',
	HOSTSTATETYPE => '$host.state_type$',
	HOSTATTEMPT => '$host.check_attempt$',
	MAXHOSTATTEMPTS => '$host.max_check_attempts$',
	SERVICEDESC => '$service.name$',
	SERVICEDISPLAYNAME => '$service.display_name$',
	SERVICESTATE => '$service.state$',
	SERVICESTATEID => '$service.state_id$',
	SERVICESTATETYPE => '$service.state_type$',
	SERVICEATTEMPT => '$service.check_attempt$',
	MAXSERVICEATTEMPTS => '$service.max_check_attempts$',
	LONGDATETIME => '$icinga.long_date_time$',
	SHORTDATETIME => '$icinga.short_date_time$',
	DATE => '$icinga.date$',
	TIME => '$icinga.time$',
	TIMET => '$icinga.timet$',
};

# Macros available only for notification commands
my $notification_macros = {
	CONTACTNAME => '$user.name$',
	CONTACTALIAS => '$user.display_name$',
	CONTACTEMAIL => '$user.email$',
	CONTACTPAGER => '$user.pager$',
	NOTIFICATIONTYPE => '$notification.type$',
};

# These macros can contain text from the network or from web users, see nms_sanitize()
my $untrusted_macros = {
	HOSTOUTPUT => '$host.output$',
	SERVICEOUTPUT => '$service.output$',
	HOSTPERFDATA => '$host.perfdata$',
	SERVICEPERFDATA => '$service.perfdata$',
	NOTIFICATIONCOMMENT => '$notification.comment$',
	NOTIFICATIONAUTHOR => '$notification.author$',
	HOSTACKCOMMENT => '$notification.comment$',
	HOSTACKAUTHOR => '$notification.author$',
	SERVICEACKCOMMENT => '$notification.comment$',
	SERVICEACKAUTHOR => '$notification.author$',
};

# Same names as in nagconf.pl
my $notification_types = {
	mattermost => { host => 'nms_host-notify-by-mattermost', service => 'nms_notify-by-mattermost' },
	sms => { host => 'nms_host-notify-by-sms', service => 'nms_notify-by-sms' },
	email => { host => 'nms_host-notify-by-email', service => 'nms_notify-by-email' },
};

sub put {#{{{
	my $string = shift;

	print $string;
}#}}}

sub warning {#{{{
	my $message = shift;

	print STDERR "WARNING: Icinga 2 config: $message\n";
}#}}}

sub quote {#{{{
	my $string = shift // '';

	$string =~ s/\\/\\\\/g;
	$string =~ s/"/\\"/g;
	$string =~ s/\n/\\n/g;
	$string =~ s/\r/\\r/g;
	$string =~ s/\t/\\t/g;

	return '"' . $string . '"';
}#}}}

sub quote_list {#{{{
	return '[ ' . join(', ', map { quote($_) } @_) . ' ]';
}#}}}

sub read_user_macros {#{{{
	open(my $file, '<:encoding(UTF-8)', $resource_file) or return;
	while ( my $line = <$file> ) {
		$line =~ /^\s*\$(USER\d+)\$\s*=\s*(.*?)\s*$/ or next;
		$user_macros->{$1} = $2;
	}
	close($file);
}#}}}

#
# Read the command and timeperiod objects of an Icinga 1 object file
#

sub read_icinga1_file {#{{{
	my $path = shift;

	open(my $file, '<', $path) or do {
		warning("can't open $path: $!");
		return;
	};
	local $/;
	my $content = decode('UTF-8', <$file>);
	close($file);

	$content =~ s/\r\n/\n/g;
	$content =~ s/\\\n\s*/ /g;

	my $type;
	my @lines;
	foreach my $line ( split(/\n/, $content) ) {
		next if $line =~ /^\s*[#;]/;
		# Semicolon starts a comment unless it is escaped. Icinga 1 keeps the backslash too.
		$line =~ s/(?<!\\);.*$//;
		$line =~ s/^\s+|\s+$//g;
		next if $line eq '';

		if ( !defined($type) ) {
			if ( $line =~ /^define\s+(\w+)\s*\{?$/ ) {
				$type = $1;
				@lines = ();
			}
		} elsif ( $line eq '}' ) {
			add_icinga1_object($path, $type, \@lines);
			undef $type;
		} elsif ( $line ne '{' ) {
			push(@lines, $line);
		}
	}
}#}}}

sub add_icinga1_object {#{{{
	my $path = shift;
	my $type = shift;
	my $lines = shift;

	if ( $type eq 'command' ) {
		my $object = { map { /^(\S+)\s+(.*)$/ ? ($1 => $2) : () } @{$lines} };
		return if !defined($object->{command_name}) || !defined($object->{command_line});
		$commands->{$object->{command_name}} = $object->{command_line};
	} elsif ( $type eq 'timeperiod' ) {
		my $object = { ranges => [], excludes => [] };
		foreach my $line ( @{$lines} ) {
			if ( $line =~ /^timeperiod_name\s+(.*)$/ ) {
				$object->{name} = $1;
			} elsif ( $line =~ /^alias\s+(.*)$/ ) {
				$object->{alias} = $1;
			} elsif ( $line =~ /^exclude\s+(.*)$/ ) {
				$object->{excludes} = [split(/\s*,\s*/, $1)];
			} elsif ( $line =~ /^(use|name|register)\s/ ) {
				warning("timeperiod templates are not supported: [$line] in $path");
			} elsif ( $line =~ /^(.*?)\s+(\d+:\d+\s*-\s*\d+:\d+(?:\s*,\s*\d+:\d+\s*-\s*\d+:\d+)*)$/ ) {
				my ( $day, $range ) = ( $1, $2 );
				$range =~ s/\s+//g;
				push(@{$object->{ranges}}, [$day, $range]);
			} else {
				warning("can't convert timeperiod line [$line] in $path");
			}
		}
		$timeperiods->{$object->{name}} = $object if defined($object->{name});
	} else {
		warning("$type objects are not converted, skipped one in $path");
	}
}#}}}

#
# Convert the macros of an Icinga 1 command line or command argument. The names of the macros which
# have no Icinga 2 equivalent are collected in the list given as the third parameter.
#

sub convert_macros {#{{{
	my $string = shift;
	my $is_notification = shift;
	my $unsupported = shift // [];

	my $result = '';
	my @parts = split(/\$/, $string, -1);
	while ( @parts ) {
		$result .= shift(@parts);
		last if !@parts;
		my $macro = shift(@parts);

		if ( !@parts ) {
			# Single dollar sign without a closing pair
			$result .= '$$' . $macro;
		} elsif ( $macro eq '' ) {
			$result .= '$$';
		} elsif ( $macro =~ /^ARG\d+$/ ) {
			$result .= '$' . $macro . '$';
		} elsif ( $macro =~ /^USER\d+$/ ) {
			( my $value = $user_macros->{$macro} // '' ) =~ s/\$/\$\$/g;
			$result .= $value;
		} elsif ( $macro =~ /^_(HOST|SERVICE|CONTACT)/ ) {
			# nag.xml can not define custom variables, Icinga 1 uses an empty value too
		} elsif ( $macro !~ /^\w+$/ ) {
			# Text between two unpaired dollar signs, Icinga 1 removes it as an unknown macro
		} elsif ( $common_macros->{$macro} ) {
			$result .= $common_macros->{$macro};
		} elsif ( $is_notification && $notification_macros->{$macro} ) {
			$result .= $notification_macros->{$macro};
		} elsif ( $is_notification && $untrusted_macros->{$macro} ) {
			$result .= '$nms_' . lc($macro) . '$';
		} else {
			push(@{$unsupported}, $macro);
		}
	}

	return $result;
}#}}}

#
# The command lines are executed by the shell with plain macro substitution like in Icinga 1
#

sub gen_command {#{{{
	my $type = shift;
	my $name = shift;
	my $command_line = shift;

	my $is_notification = $type eq 'NotificationCommand';
	my $unsupported = [];
	my $converted = convert_macros($command_line, $is_notification, $unsupported);

	if ( @{$unsupported} ) {
		# Notification and performance data commands are not check commands
		my @unknown = grep {
			!$notification_macros->{$_} && !$untrusted_macros->{$_} && !/^(LAST)?(HOST|SERVICE)/
		} @{$unsupported};
		warning("unsupported macros in command $name: " . join(', ', @unknown)) if @unknown || $is_notification;
		return 0;
	}

	put("object $type " . quote($name) . " {\n");
	put("\tcommand = " . quote_list('/bin/sh', '-c', $converted) . "\n");
	my $args = { map { $_ => 1 } $command_line =~ /\$(ARG\d+)\$/g };
	foreach my $arg ( sort keys %{$args} ) {
		put("\tvars.$arg = \"\"\n");
	}
	if ( $is_notification ) {
		my $used = { map { $_ => 1 } $command_line =~ /\$([A-Z]+)\$/g };
		foreach my $macro ( sort grep { $untrusted_macros->{$_} } keys %{$used} ) {
			put("\tvars.nms_" . lc($macro) . " = {{ nms_sanitize(macro(" . quote($untrusted_macros->{$macro}) . ")) }}\n");
		}
	}
	put("}\n\n");

	return 1;
}#}}}

sub gen_commands {#{{{
	foreach my $name ( sort keys %{$commands} ) {
		gen_command('CheckCommand', $name, $commands->{$name});
	}
}#}}}

sub gen_notification_commands {#{{{
	# Icinga 1 removes the same characters (illegal_macro_output_chars)
	put("globals.nms_sanitize = function(value) {\n");
	put("\tvar result = string(value)\n");
	put("\tfor ( c in [ \"`\", \"~\", \"\$\", \"&\", \"|\", \"'\", \"\\\"\", \"<\", \">\" ] ) {\n");
	put("\t\tresult = result.replace(c, \"\")\n");
	put("\t}\n");
	put("\treturn result\n");
	put("}\n\n");

	my $icingaweb_url = $ENV{NMS_URL} // '';
	$icingaweb_url =~ s{/+$}{};

	foreach my $type ( sort keys %{$notification_types} ) {
		foreach my $object_type ( qw(host service) ) {
			my $name = $notification_types->{$type}->{$object_type};
			next if !defined($commands->{$name});

			my $command_line = $commands->{$name};
			# The alerts of Icinga 2 must link to Icinga Web 2 instead of extinfo.cgi
			my $link = $icingaweb_url eq '' ? '' : "--icingaweburl \"$icingaweb_url/icinga2\"";
			$command_line =~ s/--cgiurl\s+("[^"]*"|\S+)/$link/;

			if ( gen_command('NotificationCommand', "nms-$object_type-$type", $command_line) ) {
				$map->{notification_command}->{$object_type}->{$type} = "nms-$object_type-$type";
			}
		}
	}
}#}}}

sub gen_timeperiods {#{{{
	foreach my $name ( sort keys %{$timeperiods} ) {
		my $e = $timeperiods->{$name};
		put("object TimePeriod " . quote($name) . " {\n");
		put("\tdisplay_name = " . quote($e->{alias} // $name) . "\n");
		put("\tranges = {\n");
		foreach my $range ( @{$e->{ranges}} ) {
			put("\t\t" . quote($range->[0]) . " = " . quote($range->[1]) . "\n");
		}
		put("\t}\n");
		if ( @{$e->{excludes}} ) {
			put("\texcludes = " . quote_list(@{$e->{excludes}}) . "\n");
			put("\tprefer_includes = false\n");
		}
		put("}\n\n");
	}
}#}}}

sub gen_users {#{{{
	my $cfg = shift;

	foreach my $e ( @{$cfg->{person}} ) {
		my $epager = $e->{epager} // '';
		my $type = $epager =~ /^http/ ? 'mattermost' : $epager =~ /@/ ? 'email' : 'sms';
		my $is_alert = ( $e->{alert} // 'no' ) ne 'no';
		$users->{$e->{id}} = { type => $type, is_alert => $is_alert };

		put("object User " . quote($e->{id}) . " {\n");
		put("\tdisplay_name = " . quote($e->{name} || $e->{id}) . "\n");
		put("\tenable_notifications = " . ( $is_alert ? 'true' : 'false' ) . "\n");
		if ( $is_alert ) {
			( my $value = $epager ) =~ s/\$/\$\$/g;
			put("\t" . ( $type eq 'email' ? 'email' : 'pager' ) . " = " . quote($value) . "\n");
		}
		put("}\n\n");
	}
}#}}}

sub gen_templates {#{{{
	# Values of generic-host, generic-service and the Icinga 1 defaults
	put(<<'EOF');
template Host "nms-host" {
	check_interval = 5m
	retry_interval = 1m
	check_timeout = 30s
	check_period = "24x7"
	enable_flapping = true
	flapping_threshold_low = 5
	flapping_threshold_high = 20
}

template Service "nms-service" {
	max_check_attempts = 3
	check_interval = 3m
	retry_interval = 3m
	check_timeout = 60s
	check_period = "24x7"
	enable_flapping = true
	flapping_threshold_low = 5
	flapping_threshold_high = 20
}

template Notification "nms-notification" {
	types = [ Problem, Recovery, Acknowledgement, Custom ]
}

EOF
}#}}}

#
# Users of a hostgroup: the members of its alertgroups
#

sub get_hostgroup_users {#{{{
	my $hostgroup = shift;

	my $result = {};
	foreach my $alertgroup ( @{$map->{hostgroup_alerts}->{$hostgroup} // []} ) {
		$result->{$_} = 1 foreach @{$map->{alertgroup_persons}->{$alertgroup} // []};
	}

	return sort keys %{$result};
}#}}}

sub gen_notifications {#{{{
	my $hostname = shift;
	my $service_name = shift;
	my $hostgroup = shift;
	my $args = shift;

	my $object_type = defined($service_name) ? 'service' : 'host';
	my $users_by_type = {};
	foreach my $user ( get_hostgroup_users($hostgroup) ) {
		next if !$users->{$user} || !$users->{$user}->{is_alert};
		push(@{$users_by_type->{$users->{$user}->{type}}}, $user);
	}

	foreach my $type ( sort keys %{$users_by_type} ) {
		my $command = $map->{notification_command}->{$object_type}->{$type};
		if ( !defined($command) ) {
			warning("no $type notification command for $object_type objects") if !$map->{warned}->{"$object_type $type"}++;
			next;
		}
		put("object Notification " . quote($type) . " {\n");
		put("\timport \"nms-notification\"\n");
		put("\thost_name = " . quote($hostname) . "\n");
		put("\tservice_name = " . quote($service_name) . "\n") if defined($service_name);
		put("\tcommand = " . quote($command) . "\n");
		put("\tusers = " . quote_list(@{$users_by_type->{$type}}) . "\n");
		put("\tstates = [ " . join(', ', @{$args->{states}}) . " ]\n");
		put("\tinterval = $args->{interval}\n");
		put("\tperiod = " . quote($args->{period}) . "\n") if $args->{period};
		put("}\n\n");
	}
}#}}}

sub gen_service {#{{{
	my $hostname = shift;
	my $name = shift;
	my $command = shift;
	my $args = shift;

	if ( $map->{services}->{$hostname}->{$name}++ ) {
		warning("duplicate service [$name] on host [$hostname] skipped");
		return;
	}

	# The arguments are separated by exclamation marks
	my @check_args = map { s/\\!/!/gr } split(/(?<!\\)!/, $command, -1);
	my $check_command = shift(@check_args) // '';

	put("object Service " . quote($name) . " {\n");
	put("\timport \"nms-service\"\n");
	put("\thost_name = " . quote($hostname) . "\n");
	put("\tcheck_command = " . quote($check_command) . "\n");
	foreach my $i ( 0 .. $#check_args ) {
		my $unsupported = [];
		put("\tvars.ARG" . ( $i + 1 ) . " = " . quote(convert_macros($check_args[$i], 0, $unsupported)) . "\n");
		warning("unsupported macros in the arguments of $hostname/$name: " . join(', ', @{$unsupported})) if @{$unsupported};
	}
	put("\tcheck_interval = $args->{check_interval}m\n") if defined($args->{check_interval});
	put("\tenable_active_checks = false\n") if $args->{is_passive_only};
	put("\tenable_passive_checks = false\n") if $args->{is_active_only};
	put("\tenable_notifications = false\n") if $args->{is_silent};
	put("\tvars.company = " . quote($args->{company}) . "\n") if defined($args->{company});
	put("}\n\n");

	gen_notifications($hostname, $name, $args->{hostgroup}, $args->{notification});
}#}}}

sub gen_httpservices {#{{{
	my $httpservices = shift;
	my $parent = shift;
	my $hostgroup = shift;
	my $company = shift;

	return if ref($httpservices) ne 'ARRAY';

	my $hostname = $parent->{id};
	# Icinga 1 services without contacts inherit the contacts of the host
	my $args = {
		hostgroup => $hostgroup,
		company => $company,
		notification => { interval => '30m', period => '24x7', states => [qw(OK Warning Critical Unknown)] },
	};

	foreach my $e ( @{$httpservices} ) {
		my $http_port = $e->{'http-port'} // 80;
		my $https_port = $e->{'http-port'} // 443;
		my $domain = $e->{'domain'} // $hostname;
		my $uri = $e->{'uri'} // '/';

		gen_service($hostname, "http_${domain}_${uri}", "nms_check_http_service!$http_port!$domain!$uri", $args) if $http_port;
		gen_service($hostname, "https_${domain}_${uri}", "nms_check_https_service!$https_port!$domain!$uri", $args) if $https_port;
		gen_service($hostname, "https_ssl_cert_$domain", "nms_check_ssl_cert_sni_14d!$domain!$https_port", $args);
	}
}#}}}

sub gen_services {#{{{
	my $services = shift;
	my $parent = shift;
	my $parent_hostgroup = shift;
	my $is_template_gen = shift;

	my $hostname = $parent->{id};
	my $is_pingservice = ( $parent->{pingservice} // '' ) eq 'enabled';
	my $has_template = $parent->{template} && $map->{hosttemplate}->{$parent->{template}};
	my $has_services = ref($services) eq 'ARRAY' && @{$services};
	my $has_httpservices = ref($parent->{'http-service'}) eq 'ARRAY' && @{$parent->{'http-service'}};

	if ( !$is_template_gen && ( $is_pingservice || ( !$has_services && !$has_template && !$has_httpservices ) ) ) {
		gen_service($hostname, 'PING', "$check_ping_cmd!100,10%!500,30%", {
			hostgroup => $parent_hostgroup,
			is_active_only => 1,
			is_silent => !$is_pingservice,
			notification => { interval => '30m', period => 'workhours', states => [qw(OK Warning Critical)] },
		});
	}

	return if ref($services) ne 'ARRAY';

	foreach my $e ( @{$services} ) {
		my @states = qw(OK Critical);
		push(@states, 'Unknown') if ( $e->{unknown} // 'yes' ) eq 'yes';
		push(@states, 'Warning') if ( $e->{warnings} // 'yes' ) eq 'yes';

		gen_service($hostname, $e->{name}, $e->{command} // 'nms_nop', {
			hostgroup => $e->{hostgroup} || $parent_hostgroup,
			check_interval => $e->{check_interval},
			is_passive_only => ( $e->{active} // 'yes' ) eq 'no',
			notification => { interval => '120m', period => $e->{check_period} || '24x7', states => \@states },
		});
	}
}#}}}

sub gen_hosts {#{{{
	my $hosts = shift;
	my $parent_id = shift;
	my $parent_hostgroup = shift;
	my $parent_company = shift;

	return if ref($hosts) ne 'ARRAY';

	foreach my $e ( @{$hosts} ) {
		next if ( $e->{ignore} // 'no' ) eq 'yes';
		my $hostgroup = $e->{hostgroup} // $parent_hostgroup // '';
		my $company = $e->{company} // $parent_company;

		put("object Host " . quote($e->{id}) . " {\n");
		put("\timport \"nms-host\"\n");
		put("\tdisplay_name = " . quote($e->{name} || $e->{id}) . "\n");
		put("\taddress = " . quote($e->{ip} || $e->{id}) . "\n");
		put("\tcheck_command = " . quote($check_host_alive_cmd) . "\n");
		put("\tmax_check_attempts = " . ( $e->{retires} // 3 ) . "\n");
		put("\tgroups = " . quote_list($hostgroup) . "\n") if $map->{hostgroup_alerts}->{$hostgroup};
		put("\tvars.company = " . quote($company) . "\n") if defined($company);
		# Used by the Icinga Web 2 role restrictions, see gen_roles()
		put("\tvars.nms_contacts = " . quote_list(get_hostgroup_users($hostgroup)) . "\n");
		put("}\n\n");

		if ( defined($parent_id) ) {
			# Icinga 1 checks the children of a failed parent too, but does not send alerts for them
			put("object Dependency \"parent\" {\n");
			put("\tparent_host_name = " . quote($parent_id) . "\n");
			put("\tchild_host_name = " . quote($e->{id}) . "\n");
			put("\tdisable_checks = false\n");
			put("\tdisable_notifications = true\n");
			put("}\n\n");
		}

		gen_notifications($e->{id}, undef, $hostgroup, {
			interval => '30m',
			period => $e->{check_period},
			states => [qw(Up Down)],
		});

		if ( $e->{template} ) {
			gen_services($map->{hosttemplate}->{$e->{template}}, $e, $hostgroup, 1);
		}
		gen_services($e->{service}, $e, $hostgroup, 0);
		gen_httpservices($e->{'http-service'}, $e, $hostgroup, $company);
		gen_hosts($e->{host}, $e->{id}, $hostgroup, $company);
	}
}#}}}

sub gen_hostgroups {#{{{
	my $cfg = shift;

	foreach my $e ( @{$cfg->{hostgroup}} ) {
		put("object HostGroup " . quote($e->{id}) . " {\n");
		put("\tdisplay_name = " . quote($e->{name} || $e->{id}) . "\n");
		put("}\n\n");
	}
}#}}}

sub gen_config {#{{{
	my $cfg = shift;

	read_user_macros();
	read_icinga1_file($_) foreach @icinga1_files;

	put("/*\n");
	put(" * Automatically generated Icinga 2 configuration file\n");
	put(" */\n\n");

	gen_timeperiods();
	gen_commands();
	gen_notification_commands();
	gen_users($cfg);
	gen_hostgroups($cfg);
	gen_templates();
	gen_hosts($cfg->{host});
}#}}}

#
# Icinga 1 authorization: the members of a_icingaadmin can see and do everything, the contacts can
# see their own hosts
#

sub gen_roles {#{{{
	my @admins = @{$map->{alertgroup_persons}->{a_icingaadmin} // []};

	put("; Automatically generated from nag.xml, manual changes will be lost\n\n");
	if ( @admins ) {
		put("[nms-admins]\n");
		put("users = \"" . join(',', @admins) . "\"\n");
		put("permissions = \"*\"\n");
		put("unrestricted = \"1\"\n\n");
	}
	put("[nms-contacts]\n");
	put("users = \"*\"\n");
	put("permissions = \"module/icingadb,module/statusmap\"\n");
	put("icingadb/filter/objects = \"host.vars.nms_contacts[*]=\$user.local_name\$\"\n");
	# The command arguments can contain passwords
	put("icingadb/denylist/variables = \"ARG*\"\n");
}#}}}

sub main {#{{{
	my $mode = shift // '';

	binmode(STDOUT, ':encoding(UTF-8)');
	binmode(STDERR, ':encoding(UTF-8)');

	my $cfg = XMLin('nag.xml', ForceArray => 1, KeyAttr => []);

	foreach my $e ( @{$cfg->{alertgroup}} ) {
		$map->{alertgroup_persons}->{$e->{id}} = [split(' ', $e->{persons} // '')];
	}
	foreach my $e ( @{$cfg->{hostgroup}} ) {
		$map->{hostgroup_alerts}->{$e->{id}} = [sort split(' ', $e->{alerts} // '')];
	}
	foreach my $e ( @{$cfg->{hosttemplate}} ) {
		$map->{hosttemplate}->{$e->{id}} = $e->{service};
	}

	if ( $mode eq 'config' ) {
		gen_config($cfg);
	} elsif ( $mode eq 'roles' ) {
		gen_roles();
	} else {
		die("Usage: $0 config|roles\n");
	}

	return 0;
}#}}}

exit main(@ARGV);
