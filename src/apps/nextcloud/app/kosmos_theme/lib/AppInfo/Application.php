<?php

declare(strict_types=1);

namespace OCA\KosmosTheme\AppInfo;

use OCP\AppFramework\App;
use OCP\AppFramework\Bootstrap\IBootContext;
use OCP\AppFramework\Bootstrap\IBootstrap;
use OCP\AppFramework\Bootstrap\IRegistrationContext;
use OCP\Util;

/**
 * Puts the platform's token sheet on every page Nextcloud renders.
 *
 * A Nextcloud app is the only supported way to add a stylesheet to its own
 * chrome: `theming_customcss` would carry the rules but not the cookie reader,
 * and there is no template hook the way Forgejo has one. This is the same
 * mechanism Nextcloud's own theming app uses.
 */
class Application extends App implements IBootstrap {
	public const APP_ID = 'kosmos_theme';

	public function __construct() {
		parent::__construct(self::APP_ID);
	}

	public function register(IRegistrationContext $context): void {
	}

	public function boot(IBootContext $context): void {
		// Order matters: the mapping reads the custom properties the token
		// sheet declares, and the runtime sets the attributes both select on.
		Util::addStyle(self::APP_ID, 'kosmos-tokens');
		Util::addStyle(self::APP_ID, 'kosmos-rgb');
		Util::addStyle(self::APP_ID, 'kosmos');
		Util::addScript(self::APP_ID, 'kosmos-theme');
	}
}
