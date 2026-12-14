package com.corp.demo.hello;

/** 简单业务类，供单元测试覆盖。 */
public class Greeter {

    /** 按时间返回问候语。 */
    public String greet(String name) {
        if (name == null || name.isBlank()) {
            return "Hello, stranger!";
        }
        return "Hello, " + name.trim() + "!";
    }

    /** 判断是否工作日（周一至周五）。 */
    public boolean isWorkday(int dayOfWeek) {
        return dayOfWeek >= 1 && dayOfWeek <= 5;
    }
}