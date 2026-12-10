// 用 mock 的 Jenkins steps 执行 vars/ 下的全局步骤
// 用法: GroovyMain run-vars.groovy <vars脚本路径> [参数JSON]
//   例: run-vars.groovy vars\mavenPackage.groovy {"appName":"maven-demo","version":"1.0.42"}
def path = args[0]
def f = new File(path)
if (!f.exists()) {
    println "文件不存在: $path"
    System.exit(2)
}

// 入参来源（优先级从高到低）：
//   1) 第二个命令行参数
//   2) 环境变量 SHAREDLIB_CFG —— run.ps1 走这条，避免 PowerShell 5.1 把 JSON 里的双引号剥掉
def rawCfg = (args.length > 1 && args[1]) ? args[1] : System.getenv('SHAREDLIB_CFG')
def cfg = rawCfg ? new groovy.json.JsonSlurper().parseText(rawCfg) : [:]
if (!(cfg instanceof Map)) {
    println "第二个参数必须是 JSON 对象，例如 {\"appName\":\"maven-demo\"}"
    System.exit(2)
}

def cls = new GroovyClassLoader(this.class.classLoader).parseClass(f)
def script = cls.getDeclaredConstructor().newInstance()
def trace = []

println "=" * 70
println "执行: ${f.name}"
println "入参: ${cfg}"
println "=" * 70

// ---- 常用 steps 的假实现：只记录，不真执行 ----
// env 是 Jenkinsfile 里的全局变量，本地没有它，补一个可读可写的 Map
def fakeEnv = [
    WORKSPACE   : '/tmp/local-test-ws',
    BUILD_NUMBER: '1',
    JOB_NAME    : 'local-test',
    GIT_COMMIT  : 'abc1234def56abcd000000000000000000000000'
]
script.metaClass.getEnv = { -> fakeEnv }
println "[env] mock 已注入: WORKSPACE=${fakeEnv.WORKSPACE}"

script.metaClass.echo = { Object m -> trace << ['echo', m.toString()]; println "[echo] ${m}" }
script.metaClass.sh = { Object cmd ->
    def one
    def returnStdout = false
    if (cmd instanceof Map) {
        one = cmd.script.toString().trim().replaceAll(/\s+/, ' ')
        returnStdout = (cmd.returnStdout == true)
    } else {
        one = cmd.toString().trim().replaceAll(/\s+/, ' ')
    }
    trace << ['sh', one + (returnStdout ? '  [returnStdout]' : '')]
    println "[sh] ${one}" + (returnStdout ? '   <- returnStdout，返回假值' : '')
    // 带 returnStdout 时给个假输出，避免脚本后续 .trim() 空指针
    return returnStdout ? 'abc1234def56abcd000000000000000000000000' : null
}
script.metaClass.error = { Object m ->
    trace << ['error', m.toString()]
    throw new RuntimeException(m.toString())
}
script.metaClass.archiveArtifacts = { Map m -> trace << ['archiveArtifacts', m.toString()]; println "[archiveArtifacts] ${m}" }
script.metaClass.withCredentials = { List creds, Closure body ->
    trace << ['withCredentials', creds?.toString()]
    println "[withCredentials] 已 mock，直接执行 body（真实凭据不会被读取）"
    body.call()
}
script.metaClass.withEnv = { Object envs, Closure body ->
    trace << ['withEnv', envs?.toString()]
    println "[withEnv] ${envs}"
    body.call()
}
script.metaClass.input = { Map m -> trace << ['input', m.toString()]; println "[input] 已 mock，返回 true"; true }
script.metaClass.timeout = { Object o, Closure body -> trace << ['timeout', o?.toString()]; body.call() }
script.metaClass.retry = { Object o, Closure body -> trace << ['retry', o?.toString()]; body.call() }
script.metaClass.lock = { Object o, Closure body -> trace << ['lock', o?.toString()]; body.call() }

// ---- 兜底：没显式 mock 的步骤不报错，打印出来并尽量继续 ----
script.metaClass.methodMissing = { String name, argsObj ->
    def a = (argsObj ?: []) as List
    println "[??] 未 mock 的步骤: ${name}(${a})"
    trace << ['UNMOCKED:' + name, a.toString()]
    if (a.size() == 1 && a[0] instanceof Closure) return a[0].call()
    if (a.size() == 1 && a[0] instanceof Map && a[0].body instanceof Closure) return a[0].body.call()
    if (a.size() == 2 && a[1] instanceof Closure) return a[1].call()
    return null
}

def result = null
def failed = null
try {
    result = script.call(cfg)
} catch (Throwable t) {
    failed = t
}

println ""
println "-" * 70
if (failed) {
    println "执行抛出: ${failed.getClass().name}"
    println "  message: ${failed.message}"
    def c = failed.cause
    while (c) { println "  cause: ${c.getClass().name} / ${c.message}"; c = c.cause }
} else {
    println "返回值: ${result}"
}
println "触发步骤 ${trace.size()} 次："
trace.eachWithIndex { e, i -> println ("  " + (i + 1) + ". " + e[0] + " -> " + e[1]) }
println "-" * 70