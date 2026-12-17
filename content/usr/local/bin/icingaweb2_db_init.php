#!/usr/bin/php
<?php

//
// Creates the database of Icinga Web 2 (user preferences) if it does not exist. The other database,
// icingadb, is created by the postgres and icingadb containers.
//

const DB_NAME = 'icingaweb2';
const SCHEMA = '/usr/share/icingaweb2/schema/pgsql.schema.sql';

function connect(string $db): PDO {
	$password = getenv('ICINGA2_DB_PASSWORD') ?: 'icinga2';

	return new PDO("pgsql:host=icinga2-db;port=5432;dbname=$db;connect_timeout=5", 'icinga2', $password, [
		PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
	]);
}

// The first start of PostgreSQL can be slow
for ($i = 0; ; $i++) {
	try {
		$db = connect('icingadb');
		break;
	} catch (PDOException $e) {
		if ($i % 12 === 0) {
			print "Waiting for the database: {$e->getMessage()}\n";
		}
		sleep(5);
	}
}

try {
	if (!$db->query("SELECT 1 FROM pg_database WHERE datname = '" . DB_NAME . "'")->fetchColumn()) {
		$db->exec('CREATE DATABASE ' . DB_NAME);
	}

	$db = connect(DB_NAME);
	if ($db->query("SELECT to_regclass('icingaweb_user_preference')")->fetchColumn() === null) {
		$db->beginTransaction();
		$db->exec(file_get_contents(SCHEMA));
		$db->commit();
		print "The database schema was successfully imported\n";
	}
} catch (PDOException $e) {
	print "ERROR: {$e->getMessage()}\n";
	exit(1);
}
