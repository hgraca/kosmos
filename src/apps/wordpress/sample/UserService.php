<?php

namespace Kosmos\WordPress\Sample;

class UserService
{
    private $users = [];

    public function addUser($name, $email)
    {
        $user = [
            'id' => count($this->users) + 1,
            'name' => $name,
            'email' => $email,
            'created_at' => date('Y-m-d H:i:s')
        ];
        
        $this->users[] = $user;
        return $user;
    }

    public function getUser($id)
    {
        foreach ($this->users as $user) {
            if ($user['id'] == $id) {
                return $user;
            }
        }
        return null;
    }

    public function getAllUsers()
    {
        return $this->users;
    }
}