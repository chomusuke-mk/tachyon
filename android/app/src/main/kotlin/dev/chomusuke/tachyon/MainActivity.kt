package dev.chomusuke.tachyon

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import dev.chomusuke.media_session.MediaSessionFlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.concurrent.Executors

class MainActivity : MediaSessionFlutterActivity() {
  private companion object {
    const val EXTERNAL_OPEN_CHANNEL = "dev.chomusuke.tachyon/external_open"
  }

  private val mainHandler = Handler(Looper.getMainLooper())
  private val ioExecutor = Executors.newSingleThreadExecutor()
  private val pendingFiles = mutableListOf<String>()

  private var externalOpenChannel: MethodChannel? = null
  private var externalOpenReady = false

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    val channel = MethodChannel(
      flutterEngine.dartExecutor.binaryMessenger,
      EXTERNAL_OPEN_CHANNEL
    )
    externalOpenChannel = channel
    channel.setMethodCallHandler { call, result ->
      if (call.method == "getInitialFiles") {
        externalOpenReady = true
        val initial = pendingFiles.toList()
        pendingFiles.clear()
        result.success(initial)
      } else {
        result.notImplemented()
      }
    }
  }

  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    handleIncomingIntent(intent)
  }

  override fun onNewIntent(intent: Intent) {
    super.onNewIntent(intent)
    setIntent(intent)
    handleIncomingIntent(intent)
  }

  override fun onDestroy() {
    ioExecutor.shutdown()
    super.onDestroy()
  }

  private fun handleIncomingIntent(intent: Intent?) {
    if (intent == null) return
    val uris = extractUris(intent)
    if (uris.isEmpty()) return

    ioExecutor.execute {
      val resolved = uris.mapNotNull { resolveUriToPlayablePath(it) }
      if (resolved.isEmpty()) return@execute
      mainHandler.post {
        if (externalOpenReady && externalOpenChannel != null) {
          externalOpenChannel?.invokeMethod("onExternalFilesOpened", resolved)
        } else {
          pendingFiles.addAll(resolved)
        }
      }
    }
  }

  private fun extractUris(intent: Intent): List<Uri> {
    val uris = linkedSetOf<Uri>()
    when (intent.action) {
      Intent.ACTION_VIEW -> {
        intent.data?.let { uris.add(it) }
        val clip = intent.clipData
        if (clip != null) {
          for (i in 0 until clip.itemCount) {
            clip.getItemAt(i).uri?.let { uris.add(it) }
          }
        }
      }
      Intent.ACTION_SEND -> {
        getParcelableUriExtra(intent, Intent.EXTRA_STREAM)?.let { uris.add(it) }
        val clip = intent.clipData
        if (clip != null) {
          for (i in 0 until clip.itemCount) {
            clip.getItemAt(i).uri?.let { uris.add(it) }
          }
        }
      }
      Intent.ACTION_SEND_MULTIPLE -> {
        getParcelableUriListExtra(intent, Intent.EXTRA_STREAM).forEach {
          uris.add(it)
        }
        val clip = intent.clipData
        if (clip != null) {
          for (i in 0 until clip.itemCount) {
            clip.getItemAt(i).uri?.let { uris.add(it) }
          }
        }
      }
    }
    return uris.toList()
  }

  private fun getParcelableUriExtra(intent: Intent, name: String): Uri? {
    return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
      intent.getParcelableExtra(name, Uri::class.java)
    } else {
      @Suppress("DEPRECATION")
      intent.getParcelableExtra(name)
    }
  }

  private fun getParcelableUriListExtra(intent: Intent, name: String): List<Uri> {
    return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
      intent.getParcelableArrayListExtra(name, Uri::class.java) ?: emptyList()
    } else {
      @Suppress("DEPRECATION")
      intent.getParcelableArrayListExtra<Uri>(name) ?: emptyList()
    }
  }

  private fun resolveUriToPlayablePath(uri: Uri): String? {
    val scheme = uri.scheme?.lowercase()
    if (scheme == "http" || scheme == "https") {
      return uri.toString()
    }
    if (scheme == "file") {
      val path = uri.path ?: return null
      val file = File(path)
      return if (file.exists() && file.isFile) file.absolutePath else null
    }
    if (scheme == "content") {
      tryResolveRealFilePath(uri)?.let { realPath ->
        return realPath
      }
      return copyContentUriToCache(uri)
    }
    return null
  }

  private fun tryResolveRealFilePath(uri: Uri): String? {
    try {
      if (DocumentsContract.isDocumentUri(this, uri) &&
        uri.authority == "com.android.externalstorage.documents"
      ) {
        val docId = DocumentsContract.getDocumentId(uri)
        val parts = docId.split(":", limit = 2)
        if (parts.size == 2 && parts[0].equals("primary", ignoreCase = true)) {
          @Suppress("DEPRECATION")
          val candidate = File(Environment.getExternalStorageDirectory(), parts[1])
          if (candidate.exists() && candidate.isFile && candidate.canRead()) {
            return candidate.absolutePath
          }
        }
      }
    } catch (_: Exception) {}

    try {
      contentResolver.query(
        uri,
        arrayOf(MediaStore.MediaColumns.DATA),
        null,
        null,
        null
      )?.use { cursor ->
        if (cursor.moveToFirst()) {
          val colIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DATA)
          if (colIdx >= 0) {
            val path = cursor.getString(colIdx)
            if (!path.isNullOrBlank()) {
              val candidate = File(path)
              if (candidate.exists() && candidate.isFile && candidate.canRead()) {
                return candidate.absolutePath
              }
            }
          }
        }
      }
    } catch (_: Exception) {}

    return null
  }

  private fun copyContentUriToCache(uri: Uri): String? {
    return try {
      val displayName = queryDisplayName(uri) ?: "opened_audio"
      val withExt = ensureExtension(displayName, uri)
      val safeName = withExt.replace(Regex("""[^\w.\-]"""), "_")
      val prefix = sha256Prefix(uri.toString())
      val cacheRoot = File(cacheDir, "opened_audio_cache").apply { mkdirs() }
      val target = File(cacheRoot, "${prefix}_$safeName")

      if (!target.exists() || target.length() <= 0L) {
        val input = contentResolver.openInputStream(uri) ?: return null
        input.use { stream ->
          FileOutputStream(target).use { out ->
            stream.copyTo(out)
          }
        }
      }
      if (target.exists() && target.length() > 0L) target.absolutePath else null
    } catch (_: Exception) {
      null
    }
  }

  private fun queryDisplayName(uri: Uri): String? {
    try {
      contentResolver.query(
        uri,
        arrayOf(OpenableColumns.DISPLAY_NAME),
        null,
        null,
        null
      )?.use { cursor ->
        if (cursor.moveToFirst()) {
          val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
          if (idx >= 0) {
            val name = cursor.getString(idx)
            if (!name.isNullOrBlank()) return name
          }
        }
      }
    } catch (_: Exception) {}
    return uri.lastPathSegment
  }

  private fun ensureExtension(name: String, uri: Uri): String {
    if (name.contains('.') && !name.endsWith('.')) return name
    val mime = contentResolver.getType(uri)
    val ext = if (mime != null) {
      MimeTypeMap.getSingleton().getExtensionFromMimeType(mime)
    } else {
      null
    }
    return if (!ext.isNullOrBlank()) "$name.$ext" else name
  }

  private fun sha256Prefix(input: String): String {
    val digest = MessageDigest.getInstance("SHA-256")
      .digest(input.toByteArray(Charsets.UTF_8))
    return digest.take(6).joinToString("") { "%02x".format(it) }
  }
}
