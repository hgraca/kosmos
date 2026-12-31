s|^\([[:space:]]*\)[$]user = [$]this->userSession->getUser();[[:space:]]*$|\1$user = $this->userSession->getUser(); if ($user !== null \&\& strpos($user->getUID(), '@') === false) { return; }|
