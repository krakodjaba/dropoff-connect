package digital.dropoff.mobile.qr

import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.EncodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeWriter
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream

object QrCodeTools {
    const val MAX_QR_PAYLOAD_BYTES = 2600
    private const val MAX_DECODE_DIMENSION = 2048
    private const val MAX_IMAGE_BYTES = 24 * 1024 * 1024

    fun encode(payload: String, size: Int = 720): Bitmap {
        require(payload.isNotBlank()) { "QR payload is empty" }
        require(payload.toByteArray(Charsets.UTF_8).size <= MAX_QR_PAYLOAD_BYTES) {
            "Данные слишком велики для одного QR-кода; экспортируй один узел"
        }
        val matrix = QRCodeWriter().encode(
            payload,
            BarcodeFormat.QR_CODE,
            size,
            size,
            mapOf(EncodeHintType.MARGIN to 2),
        )
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        for (y in 0 until size) {
            for (x in 0 until size) bitmap.setPixel(x, y, if (matrix.get(x, y)) 0xFF080A0B.toInt() else 0xFFFFFFFF.toInt())
        }
        return bitmap
    }

    fun decodeImage(context: Context, uri: Uri): String {
        val resolver = context.contentResolver
        val encoded = resolver.openInputStream(uri)?.use { it.readBounded(MAX_IMAGE_BYTES) }
            ?: throw IOException("Не удалось открыть изображение")
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(encoded, 0, encoded.size, bounds)
        require(bounds.outWidth > 0 && bounds.outHeight > 0) { "Файл не является изображением" }
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / sample > MAX_DECODE_DIMENSION) sample *= 2
        val options = BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val bitmap = BitmapFactory.decodeByteArray(encoded, 0, encoded.size, options)
            ?: throw IOException("Не удалось декодировать изображение")
        try {
            val pixels = IntArray(bitmap.width * bitmap.height)
            bitmap.getPixels(pixels, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
            val source = RGBLuminanceSource(bitmap.width, bitmap.height, pixels)
            val reader = MultiFormatReader().apply {
                setHints(mapOf(
                    DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE),
                    DecodeHintType.TRY_HARDER to true,
                ))
            }
            return reader.decode(BinaryBitmap(HybridBinarizer(source))).text
                .takeIf(String::isNotBlank)
                ?: throw IllegalArgumentException("QR-код не содержит данных")
        } catch (e: Exception) {
            throw IllegalArgumentException("Не удалось прочитать QR-код: ${e.message ?: e.javaClass.simpleName}", e)
        } finally {
            bitmap.recycle()
        }
    }

    private fun InputStream.readBounded(maxBytes: Int): ByteArray {
        val output = ByteArrayOutputStream(minOf(maxBytes, 64 * 1024))
        val buffer = ByteArray(16 * 1024)
        var total = 0
        while (true) {
            val count = read(buffer)
            if (count < 0) break
            total += count
            require(total <= maxBytes) { "Изображение QR слишком большое" }
            output.write(buffer, 0, count)
        }
        return output.toByteArray()
    }

    /** Saves to Pictures/DROP-OFF on Android 10+. No broad storage permission is requested. */
    fun saveToGallery(context: Context, payload: String): Uri {
        require(Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            "Сохранение в галерею доступно с Android 10; на Android 9 используй экспорт текста или снимок экрана"
        }
        val bitmap = encode(payload)
        var uri: Uri? = null
        try {
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, "dropoff-node-${System.currentTimeMillis()}.png")
                put(MediaStore.Images.Media.MIME_TYPE, "image/png")
                put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/DROP-OFF")
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
            val resolver = context.contentResolver
            val outputUri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                ?: throw IOException("Не удалось создать файл в галерее")
            uri = outputUri
            resolver.openOutputStream(outputUri, "w")?.use { output ->
                check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, output)) { "Не удалось записать PNG" }
            } ?: throw IOException("Не удалось открыть файл галереи")
            resolver.update(outputUri, ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }, null, null)
            return outputUri
        } catch (e: Exception) {
            uri?.let { context.contentResolver.delete(it, null, null) }
            throw e
        } finally {
            bitmap.recycle()
        }
    }
}
