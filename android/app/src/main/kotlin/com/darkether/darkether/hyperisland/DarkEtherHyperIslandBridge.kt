package com.darkether.darkether.hyperisland

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.darkether.darkether.MainActivity
import com.darkether.darkether.R
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.github.d4viddf.hyperisland_kit.HyperIslandNotification
import io.github.d4viddf.hyperisland_kit.HyperPicture
import io.github.d4viddf.hyperisland_kit.models.ImageTextInfoLeft
import io.github.d4viddf.hyperisland_kit.models.ImageTextInfoRight
import io.github.d4viddf.hyperisland_kit.models.PicInfo
import io.github.d4viddf.hyperisland_kit.models.TextInfo
import java.io.File
import java.util.Locale

/**
 * Native Xiaomi HyperIsland / Focus Notification bridge for DarkEther.
 *
 * Uses `io.github.d4viddf:hyperisland_kit:0.4.5` to emit HyperOS `miui.focus.param`
 * (`param_v2`) playback pills alongside `audio_service`'s standard MediaStyle
 * notification (preserving Bluetooth AVRCP, lockscreen, and HyperBridge compatibility).
 *
 * Throttles notification posts strictly to track or `isPlaying` state transitions
 * so swiping away the secondary card never causes intrusive per-second re-posts
 * while the native media island remains active.
 *
 * Every operation is guarded in `try/catch` so devices that restrict Focus
 * Notifications can never interrupt audio playback.
 */
class DarkEtherHyperIslandBridge(
    context: Context,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL_NAME = "com.darkether.app/hyperisland"

        private const val TAG = "DarkEtherHyperIsland"
        private const val NOTIFICATION_CHANNEL_ID = "com.darkether.app.channel.hyperisland"
        private const val NOTIFICATION_CHANNEL_NAME = "DarkEther HyperIsland"
        private const val NOTIFICATION_ID = 4109
        private const val ARTWORK_PIC_KEY = "darkether_art"

        private const val DEFAULT_ACCENT_HEX = "#8B3DFF"
        private const val SECONDARY_ACCENT_HEX = "#C77DFF"
        private const val OBSIDIAN_BG_HEX = "#0B0A0F"
        private const val UNREACHED_TRACK_HEX = "#2E2640"

        private val HEX_COLOR_REGEX = Regex("^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$")
    }

    private data class PostedIslandKey(
        val trackSignature: String,
        val isPlaying: Boolean,
    )

    private val appContext: Context = context.applicationContext
    private val postLock = Any()
    private var lastPostedKey: PostedIslandKey? = null

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isXiaomiHyperOs" -> result.success(detectXiaomiHyperOs())
            "updatePlaybackIsland" -> {
                val posted = updatePlaybackIsland(
                    trackId = call.argument<String>("trackId"),
                    title = call.argument<String>("title").orEmpty(),
                    artist = call.argument<String>("artist").orEmpty(),
                    isPlaying = call.argument<Boolean>("isPlaying") ?: false,
                    progressPercent = (call.argument<Number>("progressPercent")?.toInt() ?: 0)
                        .coerceIn(0, 100),
                    artworkPath = call.argument<String>("artworkPath"),
                    accentHex = call.argument<String>("accentHex"),
                )
                result.success(posted)
            }
            "dismissPlaybackIsland" -> {
                dismissPlaybackIsland()
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    fun detectXiaomiHyperOs(): Map<String, Any> {
        val manufacturer = Build.MANUFACTURER.orEmpty()
        val brand = Build.BRAND.orEmpty()
        val combined = "$manufacturer $brand".lowercase(Locale.ROOT)
        val isXiaomi = combined.contains("xiaomi") ||
            combined.contains("redmi") ||
            combined.contains("poco")

        val hyperOsName = readSystemProperty("ro.mi.os.version.name")
        val hyperOsIncremental = readSystemProperty("ro.mi.os.version.incremental")
        val miuiVersionName = readSystemProperty("ro.miui.ui.version.name")

        val resolvedVersion = when {
            hyperOsName.isNotBlank() -> hyperOsName
            hyperOsIncremental.isNotBlank() -> hyperOsIncremental
            miuiVersionName.isNotBlank() -> miuiVersionName
            else -> ""
        }

        val isHyperOs = isXiaomi && (
            hyperOsName.isNotBlank() ||
                hyperOsIncremental.isNotBlank() ||
                miuiVersionName.startsWith("V816", ignoreCase = true)
            )

        val focusSupported = try {
            HyperIslandNotification.isSupported(appContext)
        } catch (e: Throwable) {
            Log.w(TAG, "HyperIslandNotification.isSupported check failed: ${e.message}")
            isHyperOs
        }

        return mapOf(
            "isXiaomi" to isXiaomi,
            "isHyperOs" to isHyperOs,
            "isFocusSupported" to focusSupported,
            "manufacturer" to manufacturer,
            "brand" to brand,
            "model" to Build.MODEL.orEmpty(),
            "hyperOsVersion" to resolvedVersion,
        )
    }

    fun updatePlaybackIsland(
        trackId: String? = null,
        title: String,
        artist: String,
        isPlaying: Boolean,
        progressPercent: Int,
        artworkPath: String?,
        accentHex: String?,
    ): Boolean {
        return try {
            if (!hasNotificationPermission()) {
                return false
            }

            val safeTitle = title.trim().ifEmpty { "DarkEther" }
            val safeArtist = artist.trim().ifEmpty { "DarkEther Audio" }
            val normalizedTrackId = trackId?.trim().orEmpty()
            val normalizedArtwork = artworkPath?.trim().orEmpty()
            val trackSignature = if (normalizedTrackId.isNotEmpty()) {
                normalizedTrackId
            } else {
                "$safeTitle|$safeArtist|$normalizedArtwork"
            }
            val currentKey = PostedIslandKey(
                trackSignature = trackSignature,
                isPlaying = isPlaying,
            )

            synchronized(postLock) {
                if (lastPostedKey == currentKey) {
                    // Skip redundant per-second re-posts when neither track nor play/pause changed.
                    return true
                }
            }

            ensureNotificationChannel()

            val clampedProgress = progressPercent.coerceIn(0, 100)
            val safeAccent = sanitizeHexColor(accentHex, fallback = DEFAULT_ACCENT_HEX)
            val statusLabel = if (isPlaying) "Reproduciendo" else "En pausa"
            val tickerText = "$safeTitle · $safeArtist"

            val artworkBitmap = decodeBoundedArtwork(artworkPath)
            val picture = if (artworkBitmap != null) {
                HyperPicture(ARTWORK_PIC_KEY, artworkBitmap)
            } else {
                HyperPicture(ARTWORK_PIC_KEY, appContext, R.mipmap.ic_launcher)
            }

            val islandBuilder = HyperIslandNotification.Builder(
                appContext,
                "darkether_playback",
                tickerText,
            )
                .setEnableFloat(false)
                .setShowNotification(true)
                .setIslandConfig(
                    priority = 2,
                    dismissible = true,
                    highlightColor = safeAccent,
                )
                .setBackground(color = OBSIDIAN_BG_HEX)
                .addPicture(picture)
                .setBaseInfo(
                    title = safeTitle,
                    content = safeArtist,
                    subContent = statusLabel,
                    pictureKey = ARTWORK_PIC_KEY,
                )
                .setProgressBar(
                    progress = clampedProgress,
                    color = safeAccent,
                    colorEnd = SECONDARY_ACCENT_HEX,
                )
                .setSmallIslandCircularProgress(
                    pictureKey = ARTWORK_PIC_KEY,
                    progress = clampedProgress,
                    color = safeAccent,
                    colorUnReach = UNREACHED_TRACK_HEX,
                    isCCW = false,
                )
                .setBigIslandInfo(
                    left = ImageTextInfoLeft(
                        type = 1,
                        picInfo = PicInfo(
                            type = 1,
                            pic = ARTWORK_PIC_KEY,
                        ),
                        textInfo = TextInfo(
                            title = safeTitle,
                            content = safeArtist,
                        ),
                    ),
                    right = ImageTextInfoRight(
                        type = 1,
                        textInfo = TextInfo(
                            title = if (isPlaying) "DarkEther" else "Pausa",
                            content = statusLabel,
                        ),
                    ),
                )

            val focusExtras = Bundle().apply {
                putAll(islandBuilder.buildResourceBundle())
                putString("miui.focus.param", islandBuilder.buildJsonParam())
            }

            val launchIntent = Intent(appContext, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val contentPendingIntent = PendingIntent.getActivity(
                appContext,
                NOTIFICATION_ID,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )

            val accentInt = try {
                Color.parseColor(safeAccent)
            } catch (_: Throwable) {
                Color.parseColor(DEFAULT_ACCENT_HEX)
            }

            val notification = NotificationCompat.Builder(appContext, NOTIFICATION_CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_stat_darkether)
                .setContentTitle(safeTitle)
                .setContentText(safeArtist)
                .setSubText(statusLabel)
                .setColor(accentInt)
                .setLargeIcon(artworkBitmap)
                .setContentIntent(contentPendingIntent)
                .setOngoing(isPlaying)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                .setCategory(NotificationCompat.CATEGORY_TRANSPORT)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .addExtras(focusExtras)
                .build()

            NotificationManagerCompat.from(appContext).notify(NOTIFICATION_ID, notification)
            synchronized(postLock) {
                lastPostedKey = currentKey
            }
            true
        } catch (e: Throwable) {
            Log.w(TAG, "Unable to update HyperIsland notification safely: ${e.message}", e)
            false
        }
    }

    fun dismissPlaybackIsland() {
        synchronized(postLock) {
            lastPostedKey = null
        }
        try {
            NotificationManagerCompat.from(appContext).cancel(NOTIFICATION_ID)
        } catch (e: Throwable) {
            Log.w(TAG, "Unable to dismiss HyperIsland notification: ${e.message}")
        }
    }

    private fun ensureNotificationChannel() {
        val manager = appContext.getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(NOTIFICATION_CHANNEL_ID) != null) return

        val channel = NotificationChannel(
            NOTIFICATION_CHANNEL_ID,
            NOTIFICATION_CHANNEL_NAME,
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "Xiaomi HyperIsland playback pill for DarkEther"
            setShowBadge(false)
            setSound(null, null)
            enableVibration(false)
            lockscreenVisibility = NotificationCompat.VISIBILITY_PUBLIC
        }
        manager.createNotificationChannel(channel)
    }

    private fun hasNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            return true
        }
        return ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun decodeBoundedArtwork(artworkPath: String?): Bitmap? {
        val path = artworkPath?.trim().orEmpty()
        if (path.isEmpty()) return null
        val file = File(path)
        if (!file.exists() || !file.isFile || file.length() == 0L) return null

        return try {
            val bounds = BitmapFactory.Options().apply {
                inJustDecodeBounds = true
            }
            BitmapFactory.decodeFile(file.absolutePath, bounds)
            val width = bounds.outWidth
            val height = bounds.outHeight
            if (width <= 0 || height <= 0) return null

            var sampleSize = 1
            val maxDim = 256
            while ((width / sampleSize) > maxDim || (height / sampleSize) > maxDim) {
                sampleSize *= 2
            }

            val decodeOpts = BitmapFactory.Options().apply {
                inSampleSize = sampleSize
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            BitmapFactory.decodeFile(file.absolutePath, decodeOpts)
        } catch (_: Throwable) {
            null
        }
    }

    private fun sanitizeHexColor(raw: String?, fallback: String): String {
        val trimmed = raw?.trim().orEmpty()
        if (HEX_COLOR_REGEX.matches(trimmed)) {
            return trimmed.uppercase(Locale.ROOT)
        }
        return fallback
    }

    private fun readSystemProperty(key: String): String {
        return try {
            val clazz = Class.forName("android.os.SystemProperties")
            val method = clazz.getMethod("get", String::class.java, String::class.java)
            (method.invoke(null, key, "") as? String)?.trim().orEmpty()
        } catch (_: Throwable) {
            ""
        }
    }
}
