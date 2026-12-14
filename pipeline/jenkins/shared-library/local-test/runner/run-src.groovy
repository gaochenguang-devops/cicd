// 直接加载 src 下的类并调用（不依赖 Jenkins）
// 用法: GroovyMain run-src.groovy <类文件绝对路径>
def path = args[0]
def f = new File(path)
if (!f.exists()) {
    println "文件不存在: $path"
    System.exit(2)
}

def cls = new GroovyClassLoader(this.class.classLoader).parseClass(f)
println "=" * 70
println "类名: ${cls.name}"
println "=" * 70

def statics = cls.declaredMethods.findAll {
    java.lang.reflect.Modifier.isStatic(it.modifiers) &&
    !it.synthetic &&
    !it.name.startsWith('<')
}.sort { it.name }

if (statics.isEmpty()) {
    println "没有静态方法，尝试创建实例并列出实例方法："
    def inst = cls.getDeclaredConstructor().newInstance()
    cls.declaredMethods.findAll { !it.synthetic && !it.name.startsWith('<') }
        .sort { it.name }
        .each { println "  ${it.returnType.simpleName} ${it.name}(${it.parameterTypes*.simpleName.join(', ')})" }
    return
}

println "静态方法清单："
statics.each {
    println "  ${it.returnType.simpleName} ${it.name}(${it.parameterTypes*.simpleName.join(', ')})"
}
println ""

// 用一份示例参数去调用，能直接被 map 参数的方法会自动出结果
def sample = [appName: 'maven-demo', version: '1.0.42', branch: 'feature/login']

println "--- 自动调用（示例参数: ${sample}）---"
statics.each { m ->
    try {
        def r
        if (m.parameterCount == 0) {
            r = m.invoke(null)
        } else if (m.parameterCount == 1 && Map.isAssignableFrom(m.parameterTypes[0])) {
            r = m.invoke(null, sample)
        } else {
            println "  ${m.name}(...) 跳过：参数类型不匹配示例"
            return
        }
        println "  ${m.name}(...) = ${r}"
    } catch (Throwable t) {
        if (m.name == 'mvn' || t.getClass().name.contains('Invocation')) { /* ignore */ }
        println "  ${m.name}(...) 调用失败: ${t.cause ?: t}"
    }
}
println ""
println "提示：想验证别的入参，改本文件里 sample 那一行的值再跑一次。"