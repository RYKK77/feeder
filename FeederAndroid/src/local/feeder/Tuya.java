package local.feeder;

import android.content.Context;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.Map;
import java.util.TreeMap;
import java.util.UUID;

import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

import org.json.JSONObject;

/** Signed Tuya cloud OpenAPI client (same algorithm as feeder.py). */
final class Tuya {
    final String cid, secret, base, deviceId;
    private String token;
    private long tokenExpires;

    Tuya(JSONObject conf) {
        cid = conf.optString("access_id");
        secret = conf.optString("access_secret");
        base = conf.optString("endpoint", "https://openapi.tuyacn.com").replaceAll("/+$", "");
        deviceId = conf.optString("device_id");
    }

    /**
     * Load config from the app's private storage. A config.json pushed over adb to the
     * external files dir is first moved into private storage, so the secret does not
     * stay on shared storage.
     */
    static Tuya load(Context ctx) throws Exception {
        File priv = new File(ctx.getFilesDir(), "config.json");
        File ext = new File(ctx.getExternalFilesDir(null), "config.json");
        if (ext.exists()) {
            byte[] b = readAll(ext);
            new JSONObject(new String(b, StandardCharsets.UTF_8)); // validate before replacing
            try (FileOutputStream o = new FileOutputStream(priv)) { o.write(b); }
            ext.delete();
        }
        if (!priv.exists()) throw new Exception("还没有配置。请在电脑上用 adb 推送 config.json。");
        Tuya t = new Tuya(new JSONObject(new String(readAll(priv), StandardCharsets.UTF_8)));
        if (t.cid.isEmpty() || t.secret.isEmpty() || t.deviceId.isEmpty()) {
            throw new Exception("配置不完整（需要 access_id、access_secret、device_id）");
        }
        return t;
    }

    private static byte[] readAll(File f) throws Exception {
        try (FileInputStream in = new FileInputStream(f)) {
            byte[] b = new byte[(int) f.length()];
            int off = 0;
            for (int n; off < b.length && (n = in.read(b, off, b.length - off)) > 0; ) off += n;
            return b;
        }
    }

    static String hex(byte[] b) {
        StringBuilder s = new StringBuilder();
        for (byte x : b) s.append(String.format("%02x", x));
        return s.toString();
    }

    static String sha256(byte[] data) throws Exception {
        return hex(MessageDigest.getInstance("SHA-256").digest(data));
    }

    String hmac(String msg) throws Exception {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(secret.getBytes(StandardCharsets.UTF_8), "HmacSHA256"));
        return hex(mac.doFinal(msg.getBytes(StandardCharsets.UTF_8))).toUpperCase();
    }

    private JSONObject raw(String method, String path, Map<String, String> query, String body,
                           String accessToken) throws Exception {
        byte[] data = body == null ? new byte[0] : body.getBytes(StandardCharsets.UTF_8);
        TreeMap<String, String> q = new TreeMap<>(query == null ? new TreeMap<>() : query);
        StringBuilder signUrl = new StringBuilder(path), reqUrl = new StringBuilder(base + path);
        String sep = "?";
        for (Map.Entry<String, String> e : q.entrySet()) {
            signUrl.append(sep).append(e.getKey()).append('=').append(e.getValue());
            reqUrl.append(sep).append(URLEncoder.encode(e.getKey(), "UTF-8")).append('=')
                  .append(URLEncoder.encode(e.getValue(), "UTF-8"));
            sep = "&";
        }
        String t = String.valueOf(System.currentTimeMillis());
        String nonce = UUID.randomUUID().toString().replace("-", "");
        String sts = method + "\n" + sha256(data) + "\n\n" + signUrl;
        String tok = accessToken == null ? "" : accessToken;

        HttpURLConnection c = (HttpURLConnection) new URL(reqUrl.toString()).openConnection();
        c.setConnectTimeout(15000);
        c.setReadTimeout(15000);
        c.setRequestMethod(method);
        c.setRequestProperty("client_id", cid);
        c.setRequestProperty("sign", hmac(cid + tok + t + nonce + sts));
        c.setRequestProperty("sign_method", "HMAC-SHA256");
        c.setRequestProperty("t", t);
        c.setRequestProperty("nonce", nonce);
        c.setRequestProperty("lang", "zh");
        if (!tok.isEmpty()) c.setRequestProperty("access_token", tok);
        if (data.length > 0) {
            c.setDoOutput(true);
            c.setRequestProperty("Content-Type", "application/json");
            try (OutputStream os = c.getOutputStream()) { os.write(data); }
        }
        int code = c.getResponseCode();
        InputStream in = code < 400 ? c.getInputStream() : c.getErrorStream();
        ByteArrayOutputStream buf = new ByteArrayOutputStream();
        if (in != null) {
            byte[] b = new byte[8192];
            for (int n; (n = in.read(b)) > 0; ) buf.write(b, 0, n);
            in.close();
        }
        String text = buf.toString("UTF-8");
        if (code >= 400) throw new Exception("HTTP " + code + ": " + text);
        return new JSONObject(text);
    }

    private synchronized String token(boolean force) throws Exception {
        if (!force && token != null && System.currentTimeMillis() < tokenExpires - 60000) return token;
        TreeMap<String, String> q = new TreeMap<>();
        q.put("grant_type", "1");
        JSONObject r = raw("GET", "/v1.0/token", q, null, null);
        if (!r.optBoolean("success")) {
            throw new Exception("获取 token 失败: " + r.optInt("code") + " " + r.optString("msg"));
        }
        JSONObject res = r.getJSONObject("result");
        token = res.getString("access_token");
        tokenExpires = System.currentTimeMillis() + res.optLong("expire_time", 7200) * 1000;
        return token;
    }

    /** Business call; retries once with a fresh token when the token is rejected. */
    JSONObject call(String method, String path, Map<String, String> query, String body) throws Exception {
        JSONObject r = raw(method, path, query, body, token(false));
        int code = r.optInt("code");
        if (!r.optBoolean("success") && (code == 1010 || code == 1011)) {
            r = raw(method, path, query, body, token(true));
        }
        return r;
    }

    JSONObject feed(int portions) throws Exception {
        String body = "{\"commands\":[{\"code\":\"manual_feed\",\"value\":" + portions + "}]}";
        return call("POST", "/v1.0/iot-03/devices/" + deviceId + "/commands", null, body);
    }
}
