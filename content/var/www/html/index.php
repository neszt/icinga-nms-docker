<?php

$path = '/config/nag.xml';

header('Cache-Control: no-cache, no-store, must-revalidate');
header('Pragma: no-cache');
header('Expires: 0');

if (isset($_POST['text'])) {
	file_put_contents($path, $_POST['text']);
	shell_exec('GIT_CONFIG_STORE_SSH_URL=' . getenv('GIT_CONFIG_STORE_SSH_URL') . ' /usr/local/bin/gen_config.sh');
	die;
}

if (isset($_GET['raw']) || strpos($_SERVER['HTTP_USER_AGENT'], 'curl') === 0 || strpos($_SERVER['HTTP_USER_AGENT'], 'Wget') === 0) {
	if (is_file($path)) {
		header('Content-type: text/plain');
		print file_get_contents($path);
	} else {
		header('HTTP/1.0 404 Not Found');
	}
	die;
}

$displayUser = htmlspecialchars($_SERVER['REMOTE_USER'] ?? '', ENT_QUOTES, 'UTF-8');
$displayIp = htmlspecialchars(($_SERVER['HTTP_X_REAL_IP'] ?? '') ?: ($_SERVER['REMOTE_ADDR'] ?? ''), ENT_QUOTES, 'UTF-8');
?><!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>NMS config</title>
<style type="text/css" media="screen">
html,
body {
	height: 100%;
}

body {
	margin: 0;
	overflow: hidden;
}

#service-menu {
	position: fixed;
	top: 0;
	right: 0;
	left: 0;
	z-index: 1;
	background: #272822;
	box-sizing: border-box;
	height: 40px;
	padding: 0 12px;
	overflow-x: auto;
}

#service-menu ul {
	display: flex;
	height: 100%;
	min-width: max-content;
	gap: 16px;
	align-items: center;
	margin: 0;
	padding: 0;
	list-style: none;
}

#service-menu li + li {
	border-left: 1px solid rgba(248, 248, 242, 0.35);
	padding-left: 16px;
}

#service-menu .session-info {
	margin-left: auto;
	color: #f8f8f2;
	white-space: nowrap;
}

#service-menu a {
	color: #f8f8f2;
	text-decoration: none;
}

#service-menu a[aria-current="page"] {
	font-weight: bold;
}

#service-menu a:hover,
#service-menu a:focus {
	text-decoration: underline;
}

#service-content {
	position: fixed;
	top: 40px;
	right: 0;
	bottom: 0;
	left: 0;
}

#editor,
#service-frame {
	width: 100%;
	height: 100%;
}

#service-frame {
	display: block;
	border: 0;
}

#editor[hidden],
#service-frame[hidden] {
	display: none;
}
</style>

<script src="ace.js"></script>
</head>
<body>
<nav id="service-menu" aria-label="Monitoring services">
	<ul>
		<li><a href="#nms" data-service="nms" aria-current="page">NMS</a></li>
		<li><a href="/icinga/" data-service="icinga">Icinga</a></li>
		<li><a href="/icinga2/" data-service="icinga2">Icinga2</a></li>
		<li><a href="/smokeping/" data-service="smokeping">Smokeping</a></li>
		<li><a href="/munin/" data-service="munin">Munin</a></li>
		<li><a href="/grafana/" data-service="grafana">Grafana</a></li>
		<li><a href="/prometheus/" data-service="prometheus">Prometheus</a></li>
		<li class="session-info" aria-label="Authenticated user and client IP">
			User: <?php print $displayUser; ?> | IP: <?php print $displayIp; ?>
		</li>
	</ul>
</nav>
<main id="service-content">
<div id="editor"><?php
if (is_file($path)) {
	print htmlspecialchars(file_get_contents($path), ENT_QUOTES, 'UTF-8');
}
?></div>
<iframe id="service-frame" title="Monitoring service" hidden></iframe>
</main>
<script src="editor.js"></script>
<script>
(function() {
	var menuLinks = document.querySelectorAll('#service-menu a');
	var editor = document.getElementById('editor');
	var serviceFrame = document.getElementById('service-frame');

	function showService(link) {
		var isNms = link.dataset.service === 'nms';

		editor.hidden = !isNms;
		serviceFrame.hidden = isNms;

		if (!isNms && serviceFrame.dataset.url !== link.href) {
			serviceFrame.src = link.href;
			serviceFrame.dataset.url = link.href;
		}

		menuLinks.forEach(function(menuLink) {
			if (menuLink === link) {
				menuLink.setAttribute('aria-current', 'page');
			} else {
				menuLink.removeAttribute('aria-current');
			}
		});
	}

	menuLinks.forEach(function(link) {
		link.addEventListener('click', function(event) {
			event.preventDefault();
			showService(link);
		});
	});
})();
</script>
</body>
</html>
