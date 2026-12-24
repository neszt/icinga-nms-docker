#!/usr/bin/perl

#
# TEMPORARY, added in 2026-12: remove it together with its call in gen_config.sh when every nag.xml is converted.
#
# The commands of this repository got the nms_ prefix. This script renames them in nag.xml, it is run by
# every gen_config.sh. It does nothing if there is no old name. The original file is saved once next to it.
#

use strict;
use warnings;
use File::Copy;

my $config_dir = '/config';

# The names before the nms_ prefix. Fixed list: later nms_ commands never had an old name.
my @old_names = qw(
	check_asterisk_psql
	check_freenas_alerts check_freenas_pool
	check_http_auth_expect check_http_code check_http_port check_http_uri check_http_uri_port check_http_uri_port_expect
	check_https_auth_expect check_https_auth_hostname_ng check_https_auth_ng check_https_uri_expect
	check_librenms_alerts_all check_librenms_alerts_device check_librenms_alerts_rule check_librenms_alerts_rule_device
	check_maverix_cpu check_maverix_disk check_maverix_pgsql check_maverix_service_cdrsync
	check_maverix_service_email_sender check_maverix_service_maverix check_maverix_service_nav_sender
	check_maverix_service_sms_sender check_maverix_smoketest
	check_mbl check_munin check_mysql_nrpe check_node_exporter
	check_nrpe_dhcpd check_nrpe_dhcpd_pools check_nrpe_disk check_nrpe_log_flood check_nrpe_pgsql check_nrpe_smartmon
	check_nrpe_systemd check_nrpe_tcp_port
	check_ntp_nrpe check_ntp_time check_pgsql check_pgsql_4 check_prometheus check_raid check_service_saslauthd
	check_simap_days check_sip check_smb check_smtp_starttls check_smtp_starttls_days
	check_snmp check_snmp_temperature
	check_snmp_uptime_custom check_snmp_uptime_v2_default check_snmpengine_uptime_v2_custom
	check_ssh_only_key check_ssh_only_key_port
	check_ssl_cert_45d check_ssl_cert_7d check_ssl_cert_imap check_ssl_cert_maverix check_ssl_cert_port
	check_ssl_cert_smtp check_ssl_cert_sni check_ssl_cert_sni_14d
	check_tasmota check_thermo check_time_udp
	check_truenas_alerts check_truenas_pool check_truenas_snapshot
	host-notify-by-email host-notify-by-mattermost host-notify-by-sms
	nop notify-by-email notify-by-mattermost notify-by-sms
	snmp_alive snmp_regexp
);

sub read_file {#{{{
	my $path = shift;

	local $/;
	open(my $file, '<', $path) || die("can't open $path: $!\n");
	my $content = <$file>;
	close($file);

	return $content // '';
}#}}}

sub main {#{{{
	my $map = { map { my $new = $_; $new =~ s/_custom$//; ( $_ => "nms_$new" ) } @old_names };
	my @custom_files = grep { -f $_ } glob("$config_dir/icinga_plugins_config/* $config_dir/icinga.conf.d/*");

	# A command defined in the custom config is not renamed
	foreach my $path ( @custom_files ) {
		foreach my $name ( read_file($path) =~ /^\s*command_name\s+(\S+)/mg ) {
			if ( delete($map->{$name}) ) {
				print "$name is defined in $path, it is not renamed\n";
			}
		}
	}

	my $path = "$config_dir/nag.xml";
	my $content = read_file($path);
	my $count = {};
	$content =~ s{(\scommand\s*=\s*["'])([^"'!]+)}{
		my ($prefix, $name) = ($1, $2);
		$count->{$name}++ if $map->{$name};
		$prefix . ( $map->{$name} // $name );
	}ge;

	foreach my $name ( sort keys %{$count} ) {
		print "$name -> $map->{$name} ($count->{$name})\n";
	}
	if ( $content =~ /\scommand\s*=\s*["']check_time\.pl["'!]/ ) {
		print "WARNING: check_time.pl was removed, its script was never part of the image. Change it in $path.\n";
	}

	# The custom files are only reported, they can contain anything
	foreach my $file ( @custom_files ) {
		my $line = 0;
		foreach my $text ( split(/\n/, read_file($file)) ) {
			$line++;
			next if $text !~ /^\s*(?:check_command|event_handler|(?:host|service)_notification_commands)\s+(.*)/;
			foreach my $name ( map { s/!.*//r } split(/\s*,\s*/, $1 =~ s/\s+$//r) ) {
				print "WARNING: $file:$line uses $name, change it to $map->{$name}\n" if $map->{$name};
			}
		}
	}

	return 0 if !%{$count};

	my $backup = "$path.before-nms-prefix";
	if ( !-e $backup ) {
		copy($path, $backup) || die("can't write $backup: $!\n");
	}
	# Written in place to keep the owner and the ACL of the file
	open(my $output, '>', $path) || die("can't open $path for writing: $!\n");
	print {$output} $content or die("can't write $path: $!\n");
	close($output) || die("can't close $path: $!\n");
	print "$path is updated, the original is $backup\n";

	return 0;
}#}}}

exit main(@ARGV);
