package com.corp.demo.hello;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

class GreeterTest {

    private final Greeter greeter = new Greeter();

    @Test
    @DisplayName("正常姓名返回带感叹号的问候")
    void greetNormal() {
        assertEquals("Hello, Nexus!", greeter.greet("Nexus"));
    }

    @Test
    @DisplayName("首尾空格会被去掉")
    void greetTrim() {
        assertEquals("Hello, World!", greeter.greet("  World  "));
    }

    @Test
    @DisplayName("空值或空白返回 stranger")
    void greetBlank() {
        assertEquals("Hello, stranger!", greeter.greet(null));
        assertEquals("Hello, stranger!", greeter.greet("   "));
    }

    @Test
    @DisplayName("周一到周五是工作日")
    void workday() {
        assertTrue(greeter.isWorkday(1));
        assertTrue(greeter.isWorkday(5));
        assertFalse(greeter.isWorkday(6));
        assertFalse(greeter.isWorkday(7));
    }
}