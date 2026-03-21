<?php

namespace Kosmos\Tests\Unit\WordPress\Sample;

use Kosmos\WordPress\Sample\UserService;
use PHPUnit\Framework\TestCase;

class UserServiceTest extends TestCase
{
    private UserService $userService;

    protected function setUp(): void
    {
        $this->userService = new UserService();
    }

    public function testAddUser()
    {
        $user = $this->userService->addUser('John Doe', 'john@example.com');
        
        $this->assertIsArray($user);
        $this->assertArrayHasKey('id', $user);
        $this->assertArrayHasKey('name', $user);
        $this->assertArrayHasKey('email', $user);
        $this->assertEquals('John Doe', $user['name']);
        $this->assertEquals('john@example.com', $user['email']);
    }

    public function testGetUser()
    {
        $this->userService->addUser('John Doe', 'john@example.com');
        $user = $this->userService->getUser(1);
        
        $this->assertIsArray($user);
        $this->assertEquals('John Doe', $user['name']);
        $this->assertEquals('john@example.com', $user['email']);
    }

    public function testGetNonExistentUser()
    {
        $user = $this->userService->getUser(999);
        $this->assertNull($user);
    }

    public function testGetAllUsers()
    {
        $this->userService->addUser('John Doe', 'john@example.com');
        $this->userService->addUser('Jane Smith', 'jane@example.com');
        
        $users = $this->userService->getAllUsers();
        
        $this->assertCount(2, $users);
        $this->assertEquals('John Doe', $users[0]['name']);
        $this->assertEquals('Jane Smith', $users[1]['name']);
    }
}