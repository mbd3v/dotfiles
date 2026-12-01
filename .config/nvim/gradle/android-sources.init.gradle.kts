// Used by lua/config/kotlin_lsp.lua. Downloads the source jars of each Android
// module's debug compile classpath and lists their paths in
// build/nvim-source-jars.txt.
import org.gradle.api.attributes.Category
import org.gradle.api.attributes.DocsType

allprojects {
    for (pluginId in listOf("com.android.application", "com.android.library")) {
        // AGP creates the variant configurations after the plugin applies.
        plugins.withId(pluginId) { afterEvaluate {
            val sourceJars = configurations.getByName("debugCompileClasspath").incoming.artifactView {
                withVariantReselection()
                lenient(true)
                attributes {
                    attribute(Category.CATEGORY_ATTRIBUTE, objects.named(Category::class.java, Category.DOCUMENTATION))
                    attribute(DocsType.DOCS_TYPE_ATTRIBUTE, objects.named(DocsType::class.java, DocsType.SOURCES))
                }
            }.files
            val listFile = layout.buildDirectory.file("nvim-source-jars.txt")
            tasks.register("nvimSourceJars") {
                doLast {
                    val out = listFile.get().asFile
                    out.parentFile.mkdirs()
                    out.writeText(sourceJars.files.joinToString("\n"))
                }
            }
        } }
    }
}
