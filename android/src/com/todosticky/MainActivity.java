package com.todosticky;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.ContentValues;
import android.content.Intent;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Environment;
import android.util.Base64;
import android.webkit.JavascriptInterface;
import android.webkit.ValueCallback;
import android.webkit.WebChromeClient;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;

import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.text.SimpleDateFormat;
import java.util.Arrays;
import java.util.Date;
import java.util.List;
import java.util.Locale;

import javax.net.ssl.HostnameVerifier;
import javax.net.ssl.HttpsURLConnection;
import javax.net.ssl.SSLSession;

/**
 * TodoSticky WebView shell.
 * - Loads file:///android_asset/index.html (data lives in localStorage -> phone-local).
 * - NativeHttp bridge: page can do WebDAV PROPFIND/GET/PUT/MKCOL without WebView
 *   CORS / credential-dialog limitations (runs on JS-interface thread pool, so
 *   blocking HttpURLConnection I/O is safe).
 * - NativeIO bridge: save backup files into Downloads (scoped storage on Q+).
 * - WebChromeClient.onShowFileChooser: enables <input type=file> import.
 */
public class MainActivity extends Activity {

    private static final int REQ_FILE = 1001;
    private WebView web;
    private ValueCallback<Uri[]> filePathCallback;

    @SuppressLint("SetJavaScriptEnabled")
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        web = new WebView(this);
        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);           // localStorage persistence
        s.setAllowFileAccess(true);
        s.setAllowContentAccess(true);
        s.setCacheMode(WebSettings.LOAD_DEFAULT);
        web.setWebViewClient(new WebViewClient() {
            @Override
            public boolean shouldOverrideUrlLoading(WebView view, String url) {
                return false; // keep everything inside the shell
            }
        });
        web.setWebChromeClient(new WebChromeClient() {
            @Override
            public boolean onShowFileChooser(WebView webView, ValueCallback<Uri[]> callback,
                                             FileChooserParams fileChooserParams) {
                if (filePathCallback != null) {
                    filePathCallback.onReceiveValue(null);
                }
                filePathCallback = callback;
                Intent i = new Intent(Intent.ACTION_GET_CONTENT);
                i.addCategory(Intent.CATEGORY_OPENABLE);
                i.setType("*/*");
                try {
                    startActivityForResult(Intent.createChooser(i, "选择备份文件"), REQ_FILE);
                } catch (ActivityNotFoundException e) {
                    filePathCallback = null;
                    return false;
                }
                return true;
            }
        });
        web.addJavascriptInterface(new NativeHttp(), "NativeHttp");
        web.addJavascriptInterface(new NativeIO(), "NativeIO");
        web.loadUrl("file:///android_asset/index.html");
        setContentView(web);
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        if (requestCode == REQ_FILE && filePathCallback != null) {
            Uri[] results = null;
            if (resultCode == RESULT_OK && data != null) {
                String uriStr = data.getDataString();
                if (uriStr != null) results = new Uri[]{Uri.parse(uriStr)};
            }
            filePathCallback.onReceiveValue(results);
            filePathCallback = null;
        } else {
            super.onActivityResult(requestCode, resultCode, data);
        }
    }

    @Override
    public void onBackPressed() {
        if (web != null && web.canGoBack()) web.goBack();
        else super.onBackPressed();
    }

    /** JS bridge: http(method,url,user,pass,bodyBase64) -> JSON string {status,bodyBase64,error} */
    private static class NativeHttp {

        private static final List<String> SAFE_METHODS = Arrays.asList(
                "GET", "HEAD", "PUT", "PROPFIND", "MKCOL", "DELETE", "OPTIONS", "COPY", "MOVE");

        @JavascriptInterface
        public String http(String method, String url, String user, String pass, String bodyBase64) {
            JSONObject out = new JSONObject();
            HttpURLConnection conn = null;
            try {
                method = (method == null ? "GET" : method.trim().toUpperCase());
                if (!SAFE_METHODS.contains(method)) {
                    out.put("status", 0);
                    out.put("error", "method not allowed");
                    return out.toString();
                }
                URL u = new URL(url);
                String proto = u.getProtocol();
                if (!"http".equals(proto) && !"https".equals(proto)) {
                    out.put("status", 0);
                    out.put("error", "scheme not allowed");
                    return out.toString();
                }
                conn = (HttpURLConnection) u.openConnection();
                if (conn instanceof HttpsURLConnection) {
                    HttpsURLConnection hs = (HttpsURLConnection) conn;
                    // WebDAV hosts commonly use self-signed certs; accept them like
                    // most desktop WebDAV clients do (user's own server).
                    hs.setHostnameVerifier(new HostnameVerifier() {
                        @Override
                        public boolean verify(String hostname, SSLSession session) {
                            return true;
                        }
                    });
                }
                conn.setConnectTimeout(15000);
                conn.setReadTimeout(30000);
                conn.setInstanceFollowRedirects(true);
                conn.setRequestMethod(method);
                conn.setRequestProperty("Accept", "*/*");
                conn.setRequestProperty("Depth", "1");           // for PROPFIND
                conn.setRequestProperty("Overwrite", "T");
                String creds = (user == null ? "" : user) + ":" + (pass == null ? "" : pass);
                String b64 = Base64.encodeToString(creds.getBytes("UTF-8"), Base64.NO_WRAP);
                conn.setRequestProperty("Authorization", "Basic " + b64);

                byte[] body = null;
                if (bodyBase64 != null && bodyBase64.length() > 0) {
                    body = Base64.decode(bodyBase64, Base64.NO_WRAP);
                    conn.setDoOutput(true);
                    conn.setFixedLengthStreamingMode(body.length);
                    if ("PROPFIND".equals(method)) {
                        conn.setRequestProperty("Content-Type", "application/xml; charset=utf-8");
                    } else if ("PUT".equals(method)) {
                        conn.setRequestProperty("Content-Type", "application/json; charset=utf-8");
                    }
                }

                conn.connect();
                if (body != null) {
                    OutputStream os = conn.getOutputStream();
                    os.write(body);
                    os.flush();
                    os.close();
                }

                int status = conn.getResponseCode();
                InputStream is = (status >= 200 && status < 400) ? conn.getInputStream() : conn.getErrorStream();
                byte[] respBytes = readAll(is);

                out.put("status", status);
                out.put("bodyBase64", Base64.encodeToString(respBytes, Base64.NO_WRAP));
                return out.toString();
            } catch (Exception e) {
                try {
                    out = new JSONObject();
                    out.put("status", 0);
                    out.put("error", String.valueOf(e.getMessage()));
                } catch (Exception ignored) {
                }
                return out.toString();
            } finally {
                if (conn != null) conn.disconnect();
            }
        }

        private static byte[] readAll(InputStream is) throws Exception {
            if (is == null) return new byte[0];
            ByteArrayOutputStream bos = new ByteArrayOutputStream();
            byte[] buf = new byte[8192];
            int n;
            while ((n = is.read(buf)) > 0) bos.write(buf, 0, n);
            is.close();
            return bos.toByteArray();
        }
    }

    /** JS bridge: saveText(fileName, contentBase64) -> JSON {ok, path, error} */
    private class NativeIO {
        @JavascriptInterface
        public String saveText(String name, String contentBase64) {
            JSONObject out = new JSONObject();
            try {
                if (name == null || !name.matches("[\\w.\\- ]{1,80}")) name = "backup.txt";
                byte[] data = Base64.decode(contentBase64, Base64.NO_WRAP);
                if (Build.VERSION.SDK_INT >= 29) {
                    ContentValues cv = new ContentValues();
                    cv.put("title", name);
                    cv.put("_display_name", name);
                    cv.put("mime_type", "text/plain");
                    cv.put("relative_path", Environment.DIRECTORY_DOWNLOADS + "/TodoSticky");
                    Uri uri = getContentResolver().insert(
                            android.provider.MediaStore.Downloads.EXTERNAL_CONTENT_URI, cv);
                    if (uri == null) throw new Exception("MediaStore insert failed");
                    OutputStream os = getContentResolver().openOutputStream(uri);
                    os.write(data);
                    os.flush();
                    os.close();
                    out.put("ok", true);
                    out.put("path", "下载/TodoSticky/" + name);
                } else {
                    File dir = getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS);
                    if (dir == null) dir = new File(getFilesDir(), "downloads");
                    dir.mkdirs();
                    File f = new File(dir, name);
                    FileOutputStream fos = new FileOutputStream(f);
                    fos.write(data);
                    fos.flush();
                    fos.close();
                    out.put("ok", true);
                    out.put("path", f.getAbsolutePath());
                }
                return out.toString();
            } catch (Exception e) {
                try {
                    out = new JSONObject();
                    out.put("ok", false);
                    out.put("error", String.valueOf(e.getMessage()));
                } catch (Exception ignored) {
                }
                return out.toString();
            }
        }

        @JavascriptInterface
        public String stamp() {
            return new SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US).format(new Date());
        }
    }
}
