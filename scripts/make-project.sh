#!/usr/bin/env bash
set -e
mkdir -p app/src/main/java/com/venice/polytronremote

cat > settings.gradle.kts <<'EOF'
pluginManagement {
    repositories { google(); mavenCentral(); gradlePluginPortal() }
}
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories { google(); mavenCentral() }
}
rootProject.name = "PolytronRemote"
include(":app")
EOF

cat > build.gradle.kts <<'EOF'
plugins {
    id("com.android.application") version "8.5.2" apply false
    id("org.jetbrains.kotlin.android") version "1.9.24" apply false
}
EOF

cat > gradle.properties <<'EOF'
org.gradle.jvmargs=-Xmx2048m -Dfile.encoding=UTF-8
android.useAndroidX=true
kotlin.code.style=official
EOF

cat > app/build.gradle.kts <<'EOF'
plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.venice.polytronremote"
    compileSdk = 34

    defaultConfig {
        applicationId = "com.venice.polytronremote"
        minSdk = 26
        targetSdk = 34
        versionCode = 1
        versionName = "1.0"
    }

    buildTypes {
        release {
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.appcompat:appcompat:1.7.0")
    implementation("com.google.android.material:material:1.12.0")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.4")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")
    implementation("dev.mobile:dadb:1.2.10")
}
EOF

cat > app/src/main/AndroidManifest.xml <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-permission android:name="android.permission.INTERNET" />
    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />
    <uses-permission android:name="android.permission.ACCESS_WIFI_STATE" />
    <application
        android:allowBackup="true"
        android:icon="@android:drawable/sym_def_app_icon"
        android:label="Remote Polytron"
        android:supportsRtl="true"
        android:theme="@style/Theme.Material3.DayNight.NoActionBar">
        <activity
            android:name=".MainActivity"
            android:exported="true"
            android:screenOrientation="portrait">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
    </application>
</manifest>
EOF

cat > app/src/main/java/com/venice/polytronremote/TvClient.kt <<'EOF'
package com.venice.polytronremote

import android.content.Context
import dadb.AdbKeyPair
import dadb.Dadb
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress

object TvClient {

    private var dadb: Dadb? = null

    @Volatile
    var isConnected = false
        private set

    private fun keyPair(ctx: Context): AdbKeyPair {
        val priv = File(ctx.filesDir, "adbkey")
        val pub = File(ctx.filesDir, "adbkey.pub")
        if (!priv.exists() || !pub.exists()) AdbKeyPair.generate(priv, pub)
        return AdbKeyPair.read(priv, pub)
    }

    suspend fun connect(ctx: Context, host: String, port: Int): String =
        withContext(Dispatchers.IO) {
            close()
            val d = Dadb.create(host, port, keyPair(ctx))
            val r = d.shell("echo ok")
            if (r.exitCode != 0) {
                runCatching { d.close() }
                throw IllegalStateException("TV menolak koneksi")
            }
            dadb = d
            isConnected = true
            "Tersambung ke $host:$port"
        }

    fun close() {
        runCatching { dadb?.close() }
        dadb = null
        isConnected = false
    }

    private fun require(): Dadb =
        dadb ?: throw IllegalStateException("Belum tersambung ke TV")

    suspend fun key(code: Int) = withContext(Dispatchers.IO) {
        require().shell("input keyevent $code")
    }

    suspend fun text(value: String) = withContext(Dispatchers.IO) {
        require().shell("input text '${value.replace("'", "")}'")
    }

    suspend fun launch(pkg: String) = withContext(Dispatchers.IO) {
        require().shell("monkey -p $pkg -c android.intent.category.LAUNCHER 1")
    }

    suspend fun wakeOnLan(mac: String) = withContext(Dispatchers.IO) {
        val clean = mac.replace(":", "").replace("-", "").trim()
        require(clean.length == 12) { "MAC harus 12 digit hex" }
        val payload = ByteArray(6) { 0xFF.toByte() } +
            ByteArray(16) { i ->
                clean.substring((i % 6) * 2, (i % 6) * 2 + 2).toInt(16).toByte()
            }
        DatagramSocket().use { socket ->
            socket.broadcast = true
            val packet = DatagramPacket(
                payload, payload.size,
                InetAddress.getByName("255.255.255.255"), 9
            )
            repeat(3) { socket.send(packet) }
        }
    }
}
EOF

cat > app/src/main/java/com/venice/polytronremote/MainActivity.kt <<'EOF'
package com.venice.polytronremote

import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.GridLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.google.android.material.button.MaterialButton
import kotlinx.coroutines.launch

class MainActivity : AppCompatActivity() {

    private lateinit var status: TextView
    private lateinit var ip: EditText
    private lateinit var port: EditText
    private lateinit var mac: EditText
    private lateinit var search: EditText
    private lateinit var connectBtn: MaterialButton

    private val prefs by lazy { getSharedPreferences("cfg", MODE_PRIVATE) }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()
    private fun full() = LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT
    )
    private fun weight(w: Float) = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, w)

    private fun field(hint: String) = EditText(this).apply {
        this.hint = hint
        layoutParams = full()
    }

    private fun button(label: String, action: () -> Unit) = MaterialButton(this).apply {
        text = label
        textSize = 13f
        layoutParams = weight(1f)
        setOnClickListener { action() }
    }

    private fun row(vararg views: View) = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        views.forEach { addView(it) }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(16), dp(16), dp(16))
        }
        setContentView(ScrollView(this).apply { fillViewport = true; addView(root) })

        status = TextView(this).apply { textSize = 12f; setPadding(0, dp(8), 0, dp(8)) }
        ip = field("IP TV, misal 192.168.1.50")
        port = field("Port").apply { setText("5555"); layoutParams = weight(1f) }
        mac = field("MAC TV (untuk nyalakan)").apply { layoutParams = weight(2f) }
        search = field("Ketik untuk mencari di TV")
        connectBtn = button("Sambung") { toggle() }

        root.addView(ip)
        root.addView(row(port, mac))
        root.addView(row(connectBtn, button("Nyalakan") { sendWol() }))
        root.addView(status)
        root.addView(dpad())
        root.addView(row(
            button("Kembali") { fireKey(4) },
            button("Home") { fireKey(3) },
            button("Menu") { fireKey(82) }
        ))
        root.addView(row(
            button("VOL +") { fireKey(24) },
            button("VOL -") { fireKey(25) },
            button("Bisu") { fireKey(164) }
        ))
        root.addView(row(
            button("CH +") { fireKey(166) },
            button("CH -") { fireKey(167) },
            button("Daya") { fireKey(26) }
        ))
        root.addView(numbers())
        root.addView(row(search, button("Kirim") { sendText() }))
        root.addView(row(
            button("YouTube") { launchApp("com.google.android.youtube.tv") },
            button("Netflix") { launchApp("com.netflix.ninja") },
            button("Google TV") { launchApp("com.google.android.tvlauncher") }
        ))
        root.addView(TextView(this).apply {
            textSize = 11f
            setPadding(0, dp(12), 0, 0)
            text = "Aktifkan Debugging ADB di TV: Setelan - Tentang - tekan Build 7x - Opsi Pengembang - Debugging ADB. Saat menyambung pertama kali, izinkan kunci di layar TV."
        })

        ip.setText(prefs.getString("ip", ""))
        port.setText(prefs.getString("port", "5555"))
        mac.setText(prefs.getString("mac", ""))
        setStatus("Belum tersambung. Isi IP TV lalu tekan Sambung.")
    }

    private fun gridParams(h: Int) = GridLayout.LayoutParams().apply {
        width = 0
        height = dp(h)
        columnSpec = GridLayout.spec(GridLayout.UNDEFINED, 1f)
    }

    private fun dpad(): GridLayout {
        val grid = GridLayout(this).apply { columnCount = 3 }
        fun cell(label: String, code: Int?) {
            val v: View = if (code == null) {
                View(this).apply { layoutParams = gridParams(52) }
            } else {
                MaterialButton(this).apply {
                    text = label
                    textSize = 14f
                    layoutParams = gridParams(52)
                    setOnClickListener { fireKey(code) }
                }
            }
            grid.addView(v)
        }
        cell("", null); cell("UP", 19); cell("", null)
        cell("LEFT", 21); cell("OK", 23); cell("RIGHT", 22)
        cell("", null); cell("DOWN", 20); cell("", null)
        return grid
    }

    private fun numbers(): GridLayout {
        val grid = GridLayout(this).apply { columnCount = 3 }
        fun cell(label: String, code: Int) {
            grid.addView(MaterialButton(this).apply {
                text = label
                textSize = 14f
                layoutParams = gridParams(46)
                setOnClickListener { fireKey(code) }
            })
        }
        for (n in 1..9) cell(n.toString(), 7 + n)
        cell("INFO", 165); cell("0", 7); cell("ENTER", 66)
        return grid
    }

    override fun onDestroy() {
        super.onDestroy()
        TvClient.close()
    }

    private fun toggle() {
        if (TvClient.isConnected) {
            TvClient.close()
            setStatus("Terputus.")
            connectBtn.text = "Sambung"
            return
        }
        val host = ip.text.toString().trim()
        val p = port.text.toString().trim().toIntOrNull() ?: 5555
        if (host.isEmpty()) {
            setStatus("IP TV masih kosong.")
            return
        }
        prefs.edit().putString("ip", host).putString("port", p.toString())
            .putString("mac", mac.text.toString().trim()).apply()

        setStatus("Menyambung ke $host:$p ... izinkan kunci di layar TV.")
        lifecycleScope.launch {
            runCatching { TvClient.connect(this@MainActivity, host, p) }
                .onSuccess { setStatus(it); connectBtn.text = "Putuskan" }
                .onFailure { setStatus("Gagal: ${it.message}"); connectBtn.text = "Sambung" }
        }
    }

    private fun sendWol() {
        val m = mac.text.toString().trim()
        prefs.edit().putString("mac", m).apply()
        run("Mengirim paket bangun ke $m") { TvClient.wakeOnLan(m) }
    }

    private fun sendText() {
        val v = search.text.toString().trim()
        if (v.isEmpty()) return
        run("Mengetik: $v") { TvClient.text(v) }
        search.setText("")
    }

    private fun launchApp(pkg: String) = run("Membuka $pkg") { TvClient.launch(pkg) }
    private fun fireKey(code: Int) = run(null) { TvClient.key(code) }

    private fun run(label: String?, block: suspend () -> Any?) {
        lifecycleScope.launch {
            runCatching { block() }
                .onSuccess { if (label != null) setStatus(label) }
                .onFailure { setStatus("Gagal: ${it.message}") }
        }
    }

    private fun setStatus(message: String) {
        status.text = message
    }
}
EOF

echo "Proyek siap dibangun."
