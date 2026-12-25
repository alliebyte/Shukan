import java.io.OutputStream
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

// The Kotlin side of Shūkan: loads a Mihon extension and answers "ask extension X for Y".
// It runs inside the Java 17 VM that is linked into the app, so everything targets Java 17.
// Library versions follow Suwayomi-Server's (see NOTICE.md), because Mihon extensions are
// built against those.

plugins {
    kotlin("jvm") version "2.4.21"
    kotlin("plugin.serialization") version "2.4.21"
    application
}

repositories {
    mavenCentral()
    google { content { includeModule("com.android.tools.build", "apksig") } }
    // Only for Injekt, the fork the extensions' dependency-injection calls expect.
    maven("https://jitpack.io") {
        content { includeGroup("com.github.null2264") }
    }
}

dependencies {
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.11.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.11.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json-okio:1.11.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-protobuf:1.11.0")
    implementation("com.squareup.okhttp3:okhttp:5.5.0")
    // Instead of okhttp-brotli, whose two classes are in src/main/kotlin/okhttp3/brotli, with the system's decoder.
    implementation("org.brotli:dec:0.1.2")
    // okhttp-zstd is left out on purpose: its native library has no iOS build. See
    // src/main/kotlin/okhttp3/zstd/Zstd.kt.
    implementation("com.squareup.okio:okio:3.18.2")
    implementation("org.jsoup:jsoup:1.23.2")
    // Vendored Java 17 build of the pinned Apache-2.0 upstream revision (see NOTICE.md).
    implementation(files("libs/dex2jvm-6041373e6403.jar"))
    implementation("com.android.tools.build:apksig:9.2.0")
    implementation("io.reactivex:rxjava:1.3.8")
    implementation("com.github.null2264:injekt-koin:ee267b2e27")
    // Not a new library: the Injekt fork is built on Koin and brings 4.0.0 with it, but only
    // at run time. Declared here so the host can start it.
    implementation("io.insert-koin:koin-core:4.0.0")
}

kotlin {
    compilerOptions {
        jvmTarget = JvmTarget.JVM_17
        freeCompilerArgs.add("-Xjdk-release=17")
        // Without these, the VM generates code for every lambda and string template when it first runs,
        // which is a quarter of what starting the host costs. As classes they are in the class cache.
        freeCompilerArgs.addAll("-Xlambdas=class", "-Xsam-conversions=class", "-Xstring-concat=inline")
    }
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

tasks.withType<JavaCompile>().configureEach {
    options.release = 17
    options.compilerArgs.add("-XDstringConcat=inline")
}

application {
    mainClass = "shukan.host.MainKt"
}

// ---- Bridge contract tests (docs/bridge-contract.md section 8) ----
//
// `contractTest` builds a small test extension into its own jar, starts a server on this
// machine for it and runs every request in docs/bridge-fixtures through `Bridge.call`. No
// outside site is contacted and no test library is used (decision of 2026-10-09).
// `contract-tests.sh` runs the same thing on another Java, such as our OpenJ9 build.

val mainSources = sourceSets["main"]

sourceSets {
    create("testExtension") {
        compileClasspath += mainSources.output + mainSources.compileClasspath
    }
    // An invented extension and single workloads for tools/java-bench/run.sh; never bundled.
    create("bench") {
        compileClasspath += mainSources.output + mainSources.compileClasspath
    }
}

val unsignedTestExtensionJar =
    tasks.register<Jar>("unsignedTestExtensionJar") {
        archiveFileName = "contract-test-extension-unsigned.jar"
        destinationDirectory = layout.buildDirectory.dir("contract-test")
        from(sourceSets["testExtension"].output)
        from("src/testExtension/AndroidManifest.xml")
    }

// Signed like a repository's jars, with a test-only key (see src/testExtension/README.md), using
// the jarsigner of the Java that runs Gradle.
val testExtensionJar =
    tasks.register<Exec>("testExtensionJar") {
        val unsigned = unsignedTestExtensionJar.flatMap { it.archiveFile }
        val keystore = layout.projectDirectory.file("src/testExtension/test-signing.p12")
        val signed = layout.buildDirectory.file("contract-test/contract-test-extension.jar")
        inputs.file(unsigned)
        inputs.file(keystore)
        outputs.file(signed)
        executable = File(System.getProperty("java.home"), "bin/jarsigner").path
        // It warns that the key is self-signed and has no timestamp; true, and fine for a test key.
        standardOutput = OutputStream.nullOutputStream()
        argumentProviders.add {
            listOf(
                "-keystore", keystore.asFile.path, "-storetype", "PKCS12", "-storepass", "contracttest",
                "-digestalg", "SHA-256", "-sigalg", "SHA256withRSA",
                "-signedjar", signed.get().asFile.path, unsigned.get().asFile.path, "contracttest",
            )
        }
    }
val testExtensionJarFile = layout.buildDirectory.file("contract-test/contract-test-extension.jar")

val contractFixtures = layout.projectDirectory.dir("../docs/bridge-fixtures").asFile.path

// ---- The native backend on the Mac (shukan.host.natives.Natives) ----
//
// The app builds app/Shukan/Natives/*.c and *.m into itself (ImageIO, CoreGraphics, CoreText, JavaScriptCore,
// and URLSession for the host's HTTP transport). For the
// tests and the sweep on the Mac the same files are built into a dylib, which the scripts pass to
// Java as -Dshukan.natives=<path>, so the Mac runs the same image and JavaScript code as the phone.

val nativeSources = layout.projectDirectory.dir("../app/Shukan/Natives")
val nativeLibraryFile = layout.buildDirectory.file("natives/libshukannatives.dylib")

val nativeLibrary =
    tasks.register<Exec>("nativeLibrary") {
        val sources = fileTree(nativeSources) { include("*.c", "*.m", "*.h") }
        val javaHome = File(System.getProperty("java.home"))
        inputs.files(sources)
        outputs.file(nativeLibraryFile)
        executable = "clang"
        doFirst { nativeLibraryFile.get().asFile.parentFile.mkdirs() }
        argumentProviders.add {
            listOf(
                "-dynamiclib", "-O2", "-Wall", "-Wextra", "-Werror", "-fobjc-arc",
                "-I", "$javaHome/include", "-I", "$javaHome/include/darwin",
                "-framework", "CoreFoundation", "-framework", "CoreGraphics",
                "-framework", "CoreText", "-framework", "ImageIO", "-framework", "JavaScriptCore",
                "-framework", "Foundation", "-framework", "CFNetwork", "-lcompression",
                "-o", nativeLibraryFile.get().asFile.path,
            ) + sources.filter { it.name.endsWith(".c") || it.name.endsWith(".m") }.map { it.path }.sorted()
        }
    }

tasks.register<JavaExec>("contractTest") {
    group = "verification"
    description = "Runs the bridge contract tests on the Java that runs Gradle."
    dependsOn(testExtensionJar, "testClasses", nativeLibrary)
    classpath = sourceSets["test"].runtimeClasspath
    mainClass = "shukan.host.contract.RunnerKt"
    jvmArgs("-Dshukan.natives=" + nativeLibraryFile.get().asFile.path)
    args(testExtensionJarFile.get().asFile.path, contractFixtures)
}

// Prints what contract-tests.sh needs to run the tests on another Java.
tasks.register("printContractTestPaths") {
    dependsOn(testExtensionJar, "testClasses", nativeLibrary)
    doLast {
        println("CLASSPATH=" + sourceSets["test"].runtimeClasspath.asPath)
        println("JAR=" + testExtensionJarFile.get().asFile.path)
        println("FIXTURES=$contractFixtures")
        println("NATIVES=" + nativeLibraryFile.get().asFile.path)
    }
}
