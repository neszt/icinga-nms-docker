#!/usr/bin/perl

use strict;
use warnings;
use Digest::SHA qw(sha1_hex);
use File::Path qw(make_path);
use JSON::XS;
use Scalar::Util qw(looks_like_number);
use XML::Simple;

my $default_port = $ENV{PROMETHEUS_EXPORTER_PORT} || 9100;
# Grafana dashboard UIDs are limited to 40 characters.
my $grafana_dashboard_uid_max_length = 40;
my $source_file = $ENV{GRAFANA_DASHBOARD_SOURCE} || '/usr/local/share/grafana/dashboards/linux-servers.json';
my $node_exporter_source_file = $ENV{GRAFANA_NODE_EXPORTER_DASHBOARD_SOURCE} || '/usr/local/share/grafana/dashboards/node-exporter-full.json';
my $smokeping_source_file = $ENV{GRAFANA_SMOKEPING_DASHBOARD_SOURCE} || '/usr/local/share/grafana/dashboards/smokeping.json';
my $target_metadata_file = '/etc/prometheus/nms-targets.json';
my $datasource_dir = '/etc/grafana/provisioning/datasources';
my $dashboard_dir = '/etc/grafana/provisioning/dashboards/generated';
my $home_dashboard_dir = '/etc/grafana/dashboards';
my $home_dashboard_file = "$home_dashboard_dir/home.json";
my $fleet_datasource_name = 'Prometheus - Fleet';
my $fleet_datasource_uid = 'prometheus-fleet';

my @dashboard_sources = (
	{
		file => $node_exporter_source_file,
		filename_prefix => 'node-exporter-full',
		uid_prefix => 'node-exporter',
		title => 'Node Exporter Full',
		type => 'node-exporter-full',
		folder => 'NMS - Node Exporter Full',
		default_home => 1,
	},
	{
		file => $node_exporter_source_file,
		filename_prefix => 'node-exporter-fleet',
		uid_prefix => 'node-exporter-fleet',
		title => 'Node Exporter Full - Fleet',
		type => 'node-exporter-fleet',
		folder => 'NMS - Node Exporter Fleet',
		fleet => 1,
	},
	{
		file => $source_file,
		filename_prefix => 'linux-servers',
		uid_prefix => 'linux',
		title => 'NMSv1',
		type => 'nmsv1',
		folder => 'NMSv1',
		fallback_home => 1,
	},
	{
		file => $smokeping_source_file,
		filename_prefix => 'smokeping',
		uid_prefix => 'smokeping',
		title => 'SmokePing',
		type => 'smokeping',
		folder => 'SmokePing',
		standalone => 1,
		rawlog => 1,
	},
);

sub as_list {
	my ($value) = @_;

	return () unless defined $value;
	return @{$value} if ref($value) eq 'ARRAY';
	return values %{$value} if ref($value) eq 'HASH';
	return ($value);
}

sub get_service_entries {
	my ($services) = @_;
	my @res;

	return @res unless ref($services);
	if (ref($services) eq 'HASH') {
		foreach my $name (keys %{$services}) {
			push @res, [$name, $services->{$name}];
		}
	} elsif (ref($services) eq 'ARRAY') {
		foreach my $service (@{$services}) {
			push @res, [$service->{name} || '', $service];
		}
	}

	return @res;
}

sub is_exporter_service {
	my ($name, $service) = @_;
	my $service_name = lc($name || $service->{name} || '');
	my $command = lc($service->{command} || '');

	return $service_name =~ /(?:prometheus|node[-_]?exporter|exporter)/ ||
		$command =~ /(?:prometheus|node[-_]?exporter|exporter)/;
}

sub exporter_settings {
	my ($command) = @_;
	my @parts = split(/!/, $command || '', -1);
	my $port = $default_port;
	my $path = '/metrics';
	my $scheme = $command =~ /(?:https|ssl)/i ? 'https' : 'http';

	for (my $index = 1; $index < scalar(@parts); $index++) {
		if ($parts[$index] =~ /^\d+$/ && $parts[$index] >= 1 && $parts[$index] <= 65535) {
			$port = $parts[$index];
		} elsif ($parts[$index] =~ m{^/}) {
			$path = $parts[$index];
		}
	}

	return ($port, $path, $scheme);
}

sub target_address {
	my ($address, $port) = @_;

	$address = "[$address]" if $address =~ /:/ && $address !~ /^\[/;
	return "$address:$port";
}

sub get_hosts_prometheusinfo {
	my ($hosts, $hosttemplates) = @_;
	my @res;

	return @res unless ref($hosts) eq 'HASH';

	foreach my $host (sort keys %{$hosts}) {
		my $hi = $hosts->{$host};
		next if ($hi->{ignore} || 'no') eq 'yes';

		my @services = get_service_entries($hi->{service});
		foreach my $template_id (as_list($hi->{template})) {
			my $template = $hosttemplates->{$template_id};
			push @services, get_service_entries($template->{service}) if ref($template) eq 'HASH';
		}

		my ($service_entry) = grep { is_exporter_service($_->[0], $_->[1]) } @services;
		if ($service_entry) {
			my $address = $hi->{ip} || $host;
			my ($port, $path, $scheme) = exporter_settings($service_entry->[1]->{command});
			push @res, {
				host => $host,
				address => $address,
				port => 0 + $port,
				path => $path,
				scheme => $scheme,
				target => target_address($address, $port),
			};
		}

		if (defined $hi->{host}) {
			push @res, get_hosts_prometheusinfo($hi->{host}, $hosttemplates);
		}
	}

	return @res;
}

sub yaml_quote {
	my ($value) = @_;

	$value = '' unless defined $value;
	$value =~ s/\\/\\\\/g;
	$value =~ s/"/\\"/g;
	$value =~ s/\r/\\r/g;
	$value =~ s/\n/\\n/g;
	return '"' . $value . '"';
}

sub replace_dashboard_values {
	my ($node, $datasource_name, $datasource_uid) = @_;

	if (ref($node) eq 'HASH') {
		foreach my $key (keys %{$node}) {
			if (!ref($node->{$key}) && defined($node->{$key}) &&
				!looks_like_number($node->{$key}) &&
				$node->{$key} =~ /^\$\{(?:DS_PROMETHEUS|ds_prometheus)\}$/) {
				$node->{$key} = $key eq 'uid' ? $datasource_uid : $datasource_name;
			} else {
				replace_dashboard_values($node->{$key}, $datasource_name, $datasource_uid);
			}
		}
	} elsif (ref($node) eq 'ARRAY') {
		replace_dashboard_values($_, $datasource_name, $datasource_uid) foreach @{$node};
	}
}

sub clean_legacy_targets {
	my ($node) = @_;

	if (ref($node) eq 'HASH') {
		if (ref($node->{targets}) eq 'ARRAY') {
			foreach my $target (@{$node->{targets}}) {
				next unless ref($target) eq 'HASH';
				delete @{$target}{qw(bucketAggs dsType metrics query timeField)};
			}
		}
		clean_legacy_targets($_) foreach values %{$node};
	} elsif (ref($node) eq 'ARRAY') {
		clean_legacy_targets($_) foreach @{$node};
	}
}

sub configure_host_variable {
	my ($dashboard, $instance) = @_;
	my $templating = $dashboard->{templating} ||= {};
	my $host_variable;

	foreach my $variable (@{ref($templating->{list}) eq 'ARRAY' ? $templating->{list} : []}) {
		if (ref($variable) eq 'HASH' && ($variable->{name} || '') eq 'host') {
			$host_variable = $variable;
			last;
		}
	}

	$host_variable ||= {};
	$host_variable->{name} = 'host';
	$host_variable->{label} = 'host';
	$host_variable->{type} = 'query';
	$host_variable->{query} = 'label_values(up, instance)';
	$host_variable->{refresh} = 1;
	$host_variable->{hide} = 0;
	$host_variable->{includeAll} = JSON::XS::false;
	$host_variable->{multi} = JSON::XS::false;
	$host_variable->{current} = {
		selected => JSON::XS::true,
		text => $instance,
		value => $instance,
	};
	$host_variable->{options} = [{
		selected => JSON::XS::true,
		text => $instance,
		value => $instance,
	}];
	$templating->{list} = [$host_variable];
}

sub configure_query_variable {
	my ($variable, $name, $label, $query, $value) = @_;

	$variable->{name} = $name;
	$variable->{label} = $label;
	$variable->{type} = 'query';
	$variable->{query} = $query;
	$variable->{refresh} = 1;
	$variable->{hide} = 0;
	$variable->{includeAll} = JSON::XS::false;
	$variable->{multi} = JSON::XS::false;
	$variable->{current} = {
		selected => JSON::XS::true,
		text => $value,
		value => $value,
	};
	$variable->{options} = [{
		selected => JSON::XS::true,
		text => $value,
		value => $value,
	}];
	return $variable;
}

sub configure_fleet_query_variable {
	my ($variable, $name, $label, $query) = @_;

	$variable = configure_query_variable($variable, $name, $label, $query, 'All');
	$variable->{includeAll} = JSON::XS::true;
	$variable->{multi} = JSON::XS::true;
	$variable->{allValue} = '.*';
	$variable->{current} = {
		selected => JSON::XS::true,
		text => 'All',
		value => '$__all',
	};
	$variable->{options} = [{
		selected => JSON::XS::true,
		text => 'All',
		value => '$__all',
	}];
	return $variable;
}

sub configure_node_exporter_variables {
	my ($dashboard, $target) = @_;
	my $templating = $dashboard->{templating} ||= {};
	my $job = $target->{job} || 'node-exporter';
	my @variables = ref($templating->{list}) eq 'ARRAY' ? @{$templating->{list}} : ();
	my @configured;
	my %configured_names;

	foreach my $variable (@variables) {
		next unless ref($variable) eq 'HASH';
		my $name = $variable->{name} || '';
		next if $name eq 'ds_prometheus' || ($variable->{type} || '') eq 'datasource';

		if ($name eq 'job') {
			push @configured, configure_query_variable(
				$variable,
				'job',
				'Job',
				'label_values(up, job)',
				$job,
			);
			$configured_names{job} = 1;
		} elsif ($name eq 'node') {
			push @configured, configure_query_variable(
				$variable,
				'node',
				'Instance',
				'label_values(up{job="$job"}, instance)',
				$target->{target},
			);
			$configured_names{node} = 1;
		} elsif ($name ne 'nodename') {
			push @configured, $variable;
		}
	}

	unless ($configured_names{job}) {
		push @configured, configure_query_variable({}, 'job', 'Job', 'label_values(up, job)', $job);
	}
	unless ($configured_names{node}) {
		push @configured, configure_query_variable(
			{},
			'node',
			'Instance',
			'label_values(up{job="$job"}, instance)',
			$target->{target},
		);
	}

	$templating->{list} = \@configured;
}

sub configure_node_exporter_fleet_variables {
	my ($dashboard) = @_;
	my $templating = $dashboard->{templating} ||= {};
	my @variables = ref($templating->{list}) eq 'ARRAY' ? @{$templating->{list}} : ();
	my @configured;
	my %configured_names;

	foreach my $variable (@variables) {
		next unless ref($variable) eq 'HASH';
		my $name = $variable->{name} || '';
		next if $name eq 'ds_prometheus' || ($variable->{type} || '') eq 'datasource';

		if ($name eq 'job') {
			push @configured, configure_fleet_query_variable(
				$variable,
				'job',
				'Job',
				'label_values(up, job)',
			);
			$configured_names{job} = 1;
		} elsif ($name eq 'node') {
			push @configured, configure_fleet_query_variable(
				$variable,
				'node',
				'Instance',
				'label_values(up{job=~"$job"}, instance)',
			);
			$configured_names{node} = 1;
		} elsif ($name ne 'nodename') {
			push @configured, $variable;
		}
	}

	unless ($configured_names{job}) {
		push @configured, configure_fleet_query_variable(
			{},
			'job',
			'Job',
			'label_values(up, job)',
		);
	}
	unless ($configured_names{node}) {
		push @configured, configure_fleet_query_variable(
			{},
			'node',
			'Instance',
			'label_values(up{job=~"$job"}, instance)',
		);
	}

	$templating->{list} = \@configured;
}

sub configure_node_exporter_fleet_queries {
	my ($node) = @_;

	if (ref($node) eq 'HASH') {
		foreach my $key (keys %{$node}) {
			if ($key eq 'expr' && !ref($node->{$key}) && defined($node->{$key})) {
				$node->{$key} =~ s/(\binstance\s*)=\s*("\$node")/$1=~$2/g;
				$node->{$key} =~ s/(\bjob\s*)=\s*("\$job")/$1=~$2/g;
			} else {
				configure_node_exporter_fleet_queries($node->{$key});
			}
		}
	} elsif (ref($node) eq 'ARRAY') {
		configure_node_exporter_fleet_queries($_) foreach @{$node};
	}
}

sub configure_node_exporter_fleet_panels {
	my ($panels) = @_;

	return unless ref($panels) eq 'ARRAY';
	foreach my $panel (@{$panels}) {
		next unless ref($panel) eq 'HASH';

		my $has_targets = ref($panel->{targets}) eq 'ARRAY' && @{$panel->{targets}};
		if (($panel->{type} || '') ne 'row' && $has_targets) {
			$panel->{repeat} = 'node';
			$panel->{repeatDirection} = 'h';
			$panel->{title} = $panel->{title}
				? $panel->{title} . ' - $node'
				: '$node';
		}

		configure_node_exporter_fleet_panels($panel->{panels})
			if ref($panel->{panels}) eq 'ARRAY';
	}
}

sub load_json {
	my ($filename) = @_;
	open(my $file, '<', $filename) || die "can't read $filename: $!";
	local $/;
	my $json = <$file>;
	close($file) || die "can't close $filename: $!";
	return decode_json($json);
}

sub assign_prometheus_jobs {
	my ($targets) = @_;

	foreach my $target (@{$targets}) {
		die "invalid Prometheus target metadata\n" unless ref($target) eq 'HASH';
	}

	my %jobs;
	foreach my $target (@{$targets}) {
		my $key = ($target->{scheme} || 'http') . '|' . ($target->{path} || '/metrics');
		$jobs{$key} = $target->{job}
			if defined($target->{job}) && $target->{job} ne '';
	}

	my $job_number = 0;
	foreach my $target (@{$targets}) {
		my $key = ($target->{scheme} || 'http') . '|' . ($target->{path} || '/metrics');
		if (!exists $jobs{$key}) {
			$job_number++;
			my $job = $job_number == 1 ? 'node-exporter' : 'node-exporter-' . $job_number;
			while (grep { $_ eq $job } values %jobs) {
				$job_number++;
				$job = 'node-exporter-' . $job_number;
			}
			$jobs{$key} = $job;
		}
		$target->{job} = $jobs{$key} unless defined($target->{job}) && $target->{job} ne '';
	}
}

sub load_targets {
	my ($hosts, $hosttemplates) = @_;
	my @targets = get_hosts_prometheusinfo($hosts, $hosttemplates);

	if (-f $target_metadata_file) {
		my $metadata = load_json($target_metadata_file);
		die "invalid Prometheus target metadata in $target_metadata_file\n"
			unless ref($metadata) eq 'ARRAY';

		my %jobs_by_target;
		foreach my $target (@{$metadata}) {
			die "invalid Prometheus target metadata\n" unless ref($target) eq 'HASH';
			$jobs_by_target{$target->{target}} = $target->{job}
				if defined($target->{target}) && defined($target->{job});
		}
		foreach my $target (@targets) {
			$target->{job} = $jobs_by_target{$target->{target}}
				if exists $jobs_by_target{$target->{target}};
		}
	}

	assign_prometheus_jobs(\@targets);
	return @targets;
}

sub write_json {
	my ($filename, $value) = @_;
	open(my $file, '>', $filename) || die "can't write $filename: $!";
	binmode($file, ':encoding(UTF-8)');
	my $encoder = JSON::XS->new->canonical(1)->pretty(1);
	print {$file} $encoder->encode($value);
	close($file) || die "can't close $filename: $!";
}

sub clear_dashboard_files {
	my ($directory) = @_;

	opendir(my $dir, $directory) || die "can't open $directory: $!";
	while (my $entry = readdir($dir)) {
		next unless $entry =~ /\.json\z/;
		unlink($directory . '/' . $entry) || die "can't remove $directory/$entry: $!";
	}
	closedir($dir) || die "can't close $directory: $!";
}

sub write_datasources {
	my ($targets) = @_;
	my $filename = "$datasource_dir/datasources.yaml";
	my @datasources = @{$targets};
	if ($ENV{SMOKEPING_RAWLOG}) {
		push @datasources, {
			host => 'SmokePing',
			datasource_name => 'Prometheus - SmokePing',
			datasource_uid => 'prometheus-smokeping',
			synthetic => 1,
		};
	}

	make_path($datasource_dir);
	open(my $file, '>', $filename) || die "can't write $filename: $!";
	binmode($file, ':encoding(UTF-8)');
	print {$file} "apiVersion: 1\n";
	print {$file} "prune: true\n";
	if (!@datasources) {
		print {$file} "datasources: []\n";
		close($file) || die "can't close $filename: $!";
		return;
	}

	print {$file} "datasources:\n";
	my $index = 0;
	if (@{$targets}) {
		push @datasources, {
			host => 'Fleet',
			datasource_name => $fleet_datasource_name,
			datasource_uid => $fleet_datasource_uid,
			synthetic => 1,
		};
	}
	foreach my $target (@datasources) {
		my $name;
		my $uid;
		if ($target->{synthetic}) {
			$name = $target->{datasource_name};
			$uid = $target->{datasource_uid};
		} else {
			my $hash = substr(sha1_hex($target->{host}), 0, 24);
			$name = 'Prometheus - ' . $target->{host};
			$uid = 'prometheus-' . $hash;
			$target->{datasource_name} = $name;
			$target->{datasource_uid} = $uid;
		}
		print {$file} "  - name: " . yaml_quote($name) . "\n";
		print {$file} "    uid: " . yaml_quote($uid) . "\n";
		print {$file} "    type: prometheus\n";
		print {$file} "    access: proxy\n";
		print {$file} "    url: http://127.0.0.1:9090\n";
		print {$file} "    orgId: 1\n";
		print {$file} "    isDefault: " . ($index++ ? 'false' : 'true') . "\n";
		print {$file} "    editable: false\n";
		print {$file} "    jsonData:\n";
		print {$file} "      httpMethod: POST\n";
		print {$file} "      manageAlerts: false\n";
	}
	close($file) || die "can't close $filename: $!";
}

sub write_dashboards {
	my ($targets) = @_;

	make_path($dashboard_dir);
	make_path($home_dashboard_dir);
	unlink glob("$dashboard_dir/*.json");
	foreach my $source_config (@dashboard_sources) {
		my $source_dir = $dashboard_dir . '/' . $source_config->{folder};
		make_path($source_dir);
		clear_dashboard_files($source_dir);
	}
	unlink $home_dashboard_file;
	my @sources;
	foreach my $source_config (@dashboard_sources) {
		next if $source_config->{rawlog} && !$ENV{SMOKEPING_RAWLOG};
		if (!-f $source_config->{file}) {
			warn "Grafana dashboard source is missing: $source_config->{file}\n";
			next;
		}
		push @sources, [$source_config, load_json($source_config->{file})];
	}
	foreach my $source_entry (@sources) {
		my ($source_config, $source) = @{$source_entry};
		next unless $source_config->{standalone};

		my $dashboard = decode_json(encode_json($source));
		$dashboard->{id} = undef;
		$dashboard->{uid} = $source_config->{uid_prefix};
		$dashboard->{title} = $source_config->{title};
		delete $dashboard->{__inputs};
		clean_legacy_targets($dashboard);
		replace_dashboard_values(
			$dashboard,
			'Prometheus - SmokePing',
			'prometheus-smokeping',
		);
		my $source_dir = $dashboard_dir . '/' . $source_config->{folder};
		write_json(
			$source_dir . '/' . $source_config->{filename_prefix} . '.json',
			$dashboard,
		);
	}
	return unless @{$targets};
	foreach my $source_entry (@sources) {
		my ($source_config, $source) = @{$source_entry};
		next unless $source_config->{fleet};

		my $dashboard = decode_json(encode_json($source));
		$dashboard->{id} = undef;
		$dashboard->{uid} = $source_config->{uid_prefix};
		$dashboard->{title} = $source_config->{title};
		delete $dashboard->{__inputs};
		configure_node_exporter_fleet_variables($dashboard);
		configure_node_exporter_fleet_queries($dashboard);
		configure_node_exporter_fleet_panels($dashboard->{panels});
		clean_legacy_targets($dashboard);
		replace_dashboard_values(
			$dashboard,
			$fleet_datasource_name,
			$fleet_datasource_uid,
		);
		my $source_dir = $dashboard_dir . '/' . $source_config->{folder};
		write_json(
			$source_dir . '/' . $source_config->{filename_prefix} . '.json',
			$dashboard,
		);
	}
	my $home_written = 0;
	foreach my $target (@{$targets}) {
		foreach my $source_entry (@sources) {
			my ($source_config, $source) = @{$source_entry};
			next if $source_config->{standalone} || $source_config->{fleet};
			my $dashboard = decode_json(encode_json($source));
			my $hash = substr(sha1_hex($target->{host}), 0, 24);
			my $uid = $source_config->{uid_prefix} . '-' . $hash;
			die "Grafana dashboard UID exceeds $grafana_dashboard_uid_max_length characters: $uid\n"
				if length($uid) > $grafana_dashboard_uid_max_length;
			$dashboard->{id} = undef;
			$dashboard->{uid} = $uid;
			$dashboard->{title} = $source_config->{title} . ' - ' . $target->{host};
			delete $dashboard->{__inputs};
			if ($source_config->{type} eq 'node-exporter-full') {
				configure_node_exporter_variables($dashboard, $target);
			} else {
				configure_host_variable($dashboard, $target->{target});
			}
			clean_legacy_targets($dashboard);
			replace_dashboard_values(
				$dashboard,
				$target->{datasource_name},
				$target->{datasource_uid},
			);
			my $source_dir = $dashboard_dir . '/' . $source_config->{folder};
			write_json(
				$source_dir . '/' . $source_config->{filename_prefix} . '-' . $hash . '.json',
				$dashboard,
			);
			if (!$home_written && ($source_config->{default_home} || $source_config->{fallback_home})) {
				write_json($home_dashboard_file, $dashboard);
				$home_written = 1;
			}
		}
	}
}

sub main {
	my $config = XMLin('nag.xml', ForceArray => 1);
	my $hosttemplates = $config->{hosttemplate} || {};
	my @targets = load_targets($config->{host}, $hosttemplates);

	warn "No Prometheus exporter service found in nag.xml\n"
		unless @targets || $ENV{SMOKEPING_RAWLOG};

	write_datasources(\@targets);
	write_dashboards(\@targets);
	return 0;
}

exit main(@ARGV);