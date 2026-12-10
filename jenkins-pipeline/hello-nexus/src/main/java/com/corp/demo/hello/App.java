package com.corp.demo.hello;

import java.io.IOException;
import java.io.InputStream;
import java.time.DayOfWeek;
import java.time.LocalDateTime;
import java.util.Properties;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

public class App {

    private static final Logger log = LoggerFactory.getLogger(App.class);

    public static void main(String[] args) {
        Greeter greeter = new Greeter();
        String who = args.length > 0 ? args[0] : "Nexus";

        log.info("启动 hello-nexus");
        log.info(greeter.greet(who));

        DayOfWeek today = LocalDateTime.now().getDayOfWeek();
        log.info("今天是 {}，是否工作日：{}", today, greeter.isWorkday(today.getValue()));

        // 依赖版本信息，能证明 slf4j 是从私服拉下来的
        log.info("SLF4J 版本：{}", slf4jVersion());
        log.info("JVM：{} {}", System.getProperty("java.vendor"), System.getProperty("java.version"));
    }

    /**
     * 打成 fat jar 后，shade 会重写 MANIFEST，Package.getImplementationVersion() 变成 null，
     * 所以优先读 slf4j-api 自带的 pom.properties，读不到再回退到 Package 信息。
     */
    private static String slf4jVersion() {
        try (InputStream in = App.class.getResourceAsStream(
                "/META-INF/maven/org.slf4j/slf4j-api/pom.properties")) {
            if (in != null) {
                Properties props = new Properties();
                props.load(in);
                String v = props.getProperty("version");
                if (v != null && !v.isBlank()) {
                    return v;
                }
            }
        } catch (IOException ignored) {
            // 回退到下面的兜底逻辑
        }
        String v = Logger.class.getPackage().getImplementationVersion();
        return v != null ? v : "unknown";
    }
}