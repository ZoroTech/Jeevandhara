allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

// Older Android library plugins in this dependency graph pin compileSdk 33,
// while their AndroidX dependencies require API 34+. Match the app's compile
// SDK for library modules without changing their targetSdk or minSdk.
gradle.beforeProject {
    val project = this
    if (project != rootProject) {
        project.pluginManager.withPlugin("com.android.library") {
            val components = project.extensions.getByType<com.android.build.api.variant.LibraryAndroidComponentsExtension>()
            val setLibraryCompileSdk: (com.android.build.api.dsl.LibraryExtension) -> Unit = {
                androidDsl -> androidDsl.compileSdk = 36
            }
            components.finalizeDsl(setLibraryCompileSdk)
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}

subprojects {
    if (name == "tflite_flutter") {
        tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinCompile>().configureEach {
            compilerOptions {
                jvmTarget.set(
                    org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_11
                )
            }
        }
    }
}
