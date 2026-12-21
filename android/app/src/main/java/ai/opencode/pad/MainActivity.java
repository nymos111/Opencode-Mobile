package ai.opencode.pad;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.ComponentName;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.View;
import android.view.Window;
import android.webkit.JavascriptInterface;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Toast;

import org.json.JSONObject;

import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * Тонкая WebView-обёртка вокруг локального лаунчера OpenCode Mobile.
 *
 * Если лаунчер не запущен — просит Termux поднять сервер через универсальный
 * хук ~/.local/bin/opencode-pad-android (его создаёт install-termux.sh) и затем
 * открывает страницу. Хук сам решает, запускать ли сервер нативно в Termux
 * или внутри proot-дистрибутива. Поддерживаются два варианта Termux:
 *  - F-Droid/GitHub: сервис RUN_COMMAND (фоновый запуск);
 *  - Google Play (новые сборки): RUN_COMMAND вырезан, поэтому используем
 *    штатный termux-url-opener — шлём ссылку-триггер в TermuxFileReceiverActivity.
 */
public class MainActivity extends Activity {
    private static final String PAD_URL = "http://127.0.0.1:4719/";
    private static final String PING_URL = "http://127.0.0.1:4719/api/info";
    private static final String TERMUX_PKG = "com.termux";
    private static final String RUN_CMD_SERVICE = "com.termux.app.RunCommandService";
    private static final String FILE_RECEIVER = "com.termux.app.TermuxFileReceiverActivity";
    private static final String TERMUX_PERMISSION = "com.termux.permission.RUN_COMMAND";
    private static final String TERMUX_HOME = "/data/data/com.termux/files/home";
    private static final String TERMUX_BIN = "/data/data/com.termux/files/usr/bin";
    private static final String BASH = TERMUX_BIN + "/bash";
    // Куда нажимать терминалу: сначала заглянуть в вывод хука в Termux.
    // Должен совпадать с шаблоном в ~/bin/termux-url-opener и проходить Patterns.WEB_URL.
    private static final String TRIGGER_URL = "https://opencode.pad/start";
    private static final String RUN_LOG = TERMUX_HOME + "/opencode-pad-run.log";
    private static final String MANUAL_CMD = "bash ~/.local/bin/opencode-pad-android";
    private static final int REQ_RUN_CMD = 42;
    private static final int MAX_ATTEMPTS = 180;
    private static final int BG = Color.parseColor("#0b1020");

    private WebView web;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final ExecutorService io = Executors.newSingleThreadExecutor();
    private final StringBuilder logBuf = new StringBuilder();
    private boolean loadedPad = false;
    private boolean offlineShown = false;
    private boolean autoStarted = false;
    private boolean triggered = false;
    private boolean urlOpenerTried = false;
    private boolean checking = false;
    private boolean padError = false;
    private int attempts = 0;

    private static final String OFFLINE_HTML =
        "<!doctype html><html lang='ru'><head><meta charset='utf-8'>" +
        "<meta name='viewport' content='width=device-width,initial-scale=1,viewport-fit=cover'>" +
        "<style>" +
        "html,body{margin:0;min-height:100%;background:#0b1020;color:#e8eefc;" +
        "font:16px/1.5 system-ui,-apple-system,Roboto,sans-serif}" +
        "body{display:flex;align-items:center;justify-content:center;padding:24px;box-sizing:border-box}" +
        ".b{max-width:470px;width:100%;text-align:center}" +
        ".i{width:84px;height:84px;margin:0 auto 18px;border-radius:22px;" +
        "background:linear-gradient(160deg,#101a33,#182a52);border:1px solid #243050;" +
        "display:flex;align-items:center;justify-content:center;" +
        "font:700 34px ui-monospace,monospace;color:#4ae3a2;letter-spacing:-2px}" +
        "h1{font-size:21px;margin:0 0 8px}p{color:#8b97b5;font-size:14px;margin:0 0 18px}" +
        "button{padding:13px 20px;border:0;border-radius:14px;font:600 15px inherit;min-height:44px;" +
        "background:linear-gradient(180deg,#6aa7ff,#4b86ee);color:#fff;margin:4px}" +
        "button.g{background:#1a2440;color:#cfe0ff;border:1px solid #2a3a5e}" +
        "pre{text-align:left;background:#070b16;border:1px solid #1e2a48;border-radius:12px;" +
        "padding:12px;margin:18px 0 0;max-height:190px;overflow:auto;white-space:pre-wrap;" +
        "font:12px/1.45 ui-monospace,monospace;color:#9fb0d0}" +
        ".p{color:#8b97b5;font-size:13px;margin-top:12px}" +
        "</style></head><body><div class='b'>" +
        "<div class='i'>&gt;_</div>" +
        "<h1>Запускаю OpenCode…</h1>" +
        "<p>Лаунчер ещё не отвечает. Открою Termux — он поднимет сервер " +
        "OpenCode и вернёт тебя сюда.</p>" +
        "<div class='p' id='s'>Проверяю сервер…</div>" +
        "<button onclick='Pad.start()'>Запустить</button>" +
        "<button class='g' onclick='Pad.retry()'>Обновить</button>" +
        "<button class='g' onclick='Pad.openTermux()'>Открыть Termux</button>" +
        "<button class='g' onclick='Pad.copyCommand()'>Скопировать команду</button>" +
        "<button class='g' onclick='Pad.openExternal()'>В браузере</button>" +
        "<pre id='log'></pre>" +
        "<script>" +
        "window.padLog=function(s){var e=document.getElementById('log');" +
        "e.textContent+=(e.textContent?'\\n':'')+s;e.scrollTop=e.scrollHeight;};" +
        "window.padStatus=function(s){document.getElementById('s').textContent=s;};" +
        "</script>" +
        "</div></body></html>";

    @SuppressLint("SetJavaScriptEnabled")
    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        Window w = getWindow();
        w.setStatusBarColor(BG);
        w.setNavigationBarColor(BG);

        web = new WebView(this);
        web.setBackgroundColor(BG);
        web.setOverScrollMode(View.OVER_SCROLL_NEVER);
        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setDatabaseEnabled(true);
        s.setLoadWithOverviewMode(true);
        s.setUseWideViewPort(true);
        s.setCacheMode(WebSettings.LOAD_DEFAULT);
        s.setMediaPlaybackRequiresUserGesture(false);
        s.setAllowFileAccess(false);
        s.setAllowContentAccess(false);
        s.setSupportZoom(false);
        s.setBuiltInZoomControls(false);
        s.setMixedContentMode(WebSettings.MIXED_CONTENT_ALWAYS_ALLOW);
        s.setUserAgentString(s.getUserAgentString() + " OpenCodeMobile/1.4");

        web.addJavascriptInterface(new Bridge(), "Pad");
        web.setWebViewClient(new WebViewClient() {
            @Override
            public void onPageFinished(WebView v, String url) {
                if (url != null && url.startsWith(PAD_URL) && !padError) {
                    loadedPad = true;
                    offlineShown = false;
                    logBuf.setLength(0);
                }
                padError = false;
            }

            @Override
            public void onReceivedError(WebView v, WebResourceRequest req, WebResourceError err) {
                if (req.isForMainFrame() && req.getUrl().toString().startsWith("http://127.0.0.1")) {
                    padError = true;
                    showOffline();
                }
            }

            @Override
            public boolean onRenderProcessGone(WebView v, RenderProcessGoneDetail detail) {
                if (web != null) {
                    web.destroy();
                    web = null;
                }
                recreate();
                return true;
            }
        });
        setContentView(web);

        web.loadUrl(PAD_URL);
        // Если страница не открылась за 1 с — проверяем сервер и при необходимости
        // запускаем его через Termux.
        ui.postDelayed(new Runnable() {
            @Override public void run() {
                if (loadedPad || offlineShown || web == null) return;
                checking = true;
                io.execute(new Runnable() {
                    @Override public void run() {
                        final boolean up = ping();
                        ui.post(new Runnable() {
                            @Override public void run() {
                                checking = false;
                                if (loadedPad || offlineShown || web == null) return;
                                if (up) {
                                    web.loadUrl(PAD_URL);
                                } else {
                                    showOffline();
                                }
                            }
                        });
                    }
                });
            }
        }, 1000);
    }

    @Override
    protected void onResume() {
        super.onResume();
        // Вернулись из Termux — сразу проверяем сервер, не дожидаясь таймера.
        if (!loadedPad && offlineShown && !checking) {
            attempts = 0;
            poll();
        }
    }

    private String now() {
        return new SimpleDateFormat("HH:mm:ss", Locale.US).format(new Date());
    }

    private void log(final String msg) {
        final String line = now() + "  " + msg;
        logBuf.append(line).append('\n');
        if (logBuf.length() > 16000) logBuf.delete(0, logBuf.length() - 12000);
        ui.post(new Runnable() {
            @Override public void run() {
                if (offlineShown && web != null) {
                    web.evaluateJavascript(
                        "window.padLog&&padLog(" + JSONObject.quote(line) + ")", null);
                }
            }
        });
    }

    private void status(final String msg) {
        ui.post(new Runnable() {
            @Override public void run() {
                if (offlineShown && web != null) {
                    web.evaluateJavascript(
                        "window.padStatus&&padStatus(" + JSONObject.quote(msg) + ")", null);
                }
            }
        });
    }

    private void showOffline() {
        if (web == null || offlineShown) return;
        loadedPad = false;
        offlineShown = true;
        web.loadDataWithBaseURL(null, OFFLINE_HTML, "text/html", "utf-8", null);
        final String buffered = logBuf.toString();
        // После загрузки страницы вернём накопленный лог в новый документ.
        ui.postDelayed(new Runnable() {
            @Override public void run() {
                if (offlineShown && web != null && buffered.length() > 0) {
                    web.evaluateJavascript(
                        "window.padLog&&padLog(" + JSONObject.quote(buffered) + ")", null);
                }
            }
        }, 150);
        attempts = 0;
        if (!autoStarted) {
            autoStarted = true;
            startServer(false);
        } else if (!triggered) {
            startServer(false);
        } else if (!checking) {
            poll();
        }
    }

    private boolean termuxInstalled() {
        try {
            getPackageManager().getPackageInfo(TERMUX_PKG, 0);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    private boolean hasRunCommand() {
        try {
            getPackageManager().getServiceInfo(
                new ComponentName(TERMUX_PKG, RUN_CMD_SERVICE), 0);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    private boolean hasFileReceiver() {
        try {
            getPackageManager().getActivityInfo(
                new ComponentName(TERMUX_PKG, FILE_RECEIVER), 0);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    /** F-Droid/GitHub Termux: фоновый запуск через RUN_COMMAND. */
    private Intent runIntent() {
        Intent i = new Intent();
        i.setComponent(new ComponentName(TERMUX_PKG, RUN_CMD_SERVICE));
        i.setAction("com.termux.RUN_COMMAND");
        i.putExtra("com.termux.RUN_COMMAND_PATH", BASH);
        // Весь выбор окружения (нативный Termux или proot) — в хуке, который
        // ставит install-termux.sh. APK не зависит от конкретного дистрибутива.
        i.putExtra("com.termux.RUN_COMMAND_ARGUMENTS", new String[]{
                "-c",
                "export PATH=" + TERMUX_BIN + ":$PATH; " +
                "{ echo \"=== $(date) start ===\"; " +
                "if [ -f \"$HOME/.local/bin/opencode-pad-android\" ]; then " +
                "exec " + BASH + " \"$HOME/.local/bin/opencode-pad-android\"; " +
                "else echo \"Хук OpenCode Mobile не установлен. Запусти ./install-termux.sh в Termux.\"; exit 127; fi; } " +
                ">> " + RUN_LOG + " 2>&1"
        });
        i.putExtra("com.termux.RUN_COMMAND_WORKDIR", TERMUX_HOME);
        i.putExtra("com.termux.RUN_COMMAND_BACKGROUND", true);
        i.putExtra("com.termux.RUN_COMMAND_SESSION_ACTION", "0");
        return i;
    }

    /**
     * Google Play Termux (без RUN_COMMAND): шлём ссылку-триггер в
     * TermuxFileReceiverActivity, который запускает ~/bin/termux-url-opener.
     */
    private void triggerViaUrlOpener() {
        urlOpenerTried = true;
        Intent i = new Intent(Intent.ACTION_SEND);
        i.setType("text/plain");
        i.putExtra(Intent.EXTRA_TEXT, TRIGGER_URL);
        i.setClassName(TERMUX_PKG, FILE_RECEIVER);
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        startActivity(i);
    }

    private void startServer(boolean force) {
        if (!termuxInstalled()) {
            log("Termux не найден (пакет com.termux)");
            status("Установи Termux");
            return;
        }
        if (!force && triggered) {
            poll();
            return;
        }
        triggered = true;
        attempts = 0;

        if (hasRunCommand()) {
            if (checkSelfPermission(TERMUX_PERMISSION) != PackageManager.PERMISSION_GRANTED) {
                log("Termux (F-Droid): запрашиваю разрешение RUN_COMMAND");
                status("Разреши OpenCode Mobile запускать команды в Termux");
                try {
                    requestPermissions(new String[]{TERMUX_PERMISSION}, REQ_RUN_CMD);
                } catch (Throwable e) {
                    log("Не удалось запросить разрешение: " + e.getMessage());
                }
                poll();
                return;
            }
            log("Termux поддерживает RUN_COMMAND — запускаю сервер в фоне");
            try {
                startService(runIntent());
                log("Команда отправлена, жду сервер на 127.0.0.1:4719");
                status("Запускаю сервер в Termux…");
            } catch (Throwable e) {
                log("Ошибка RUN_COMMAND: " + e.getClass().getSimpleName() + ": " + e.getMessage());
                if (hasFileReceiver()) {
                    try {
                        triggerViaUrlOpener();
                        log("Пробую termux-url-opener…");
                    } catch (Throwable e2) {
                        log("termux-url-opener тоже не сработал: " + e2.getMessage());
                    }
                }
            }
            poll();
            return;
        }

        if (hasFileReceiver()) {
            log("Termux (Play Store): RUN_COMMAND нет, использую termux-url-opener");
            try {
                triggerViaUrlOpener();
                log("Открываю Termux для запуска сервера OpenCode…");
                status("Termux запускает сервер, сейчас вернусь…");
            } catch (Throwable e) {
                log("Не удалось открыть Termux: " + e.getClass().getSimpleName() + ": " + e.getMessage());
                status("Не удалось открыть Termux");
                toast("Не удалось открыть Termux: " + e.getMessage());
            }
            poll();
            return;
        }

        log("Termux установлен, но не поддерживает внешний запуск");
        status("Обнови Termux (F-Droid) или проверь установку");
    }

    private void poll() {
        if (loadedPad || checking) return;
        if (attempts > MAX_ATTEMPTS) {
            log("Сервер не ответил за отведённое время");
            log("Хук OpenCode Mobile не установлен: запусти ./install-termux.sh в Termux");
            log("Проверь в Termux: cat ~/opencode-pad-run.log");
            log("Или запусти вручную: " + MANUAL_CMD);
            status("Сервер не отвечает — проверь лог в Termux");
            return;
        }
        attempts++;
        // RUN_COMMAND может молча не сработать (например, в Termux выключен
        // allow-external-apps). Через ~14 секунд пробуем запасной путь через
        // termux-url-opener, если он доступен.
        if (attempts == 24 && !urlOpenerTried && hasRunCommand() && hasFileReceiver()
                && checkSelfPermission(TERMUX_PERMISSION) == PackageManager.PERMISSION_GRANTED) {
            log("RUN_COMMAND не ответил — пробую termux-url-opener");
            try {
                triggerViaUrlOpener();
            } catch (Throwable e) {
                log("termux-url-opener не сработал: " + e.getMessage());
            }
        }
        if (attempts == 1 || attempts % 8 == 0) {
            int sec = (int) Math.round(attempts * 0.7);
            status("Жду сервер… " + sec + " с");
            if (attempts % 8 == 0) log("всё ещё жду сервер (" + sec + " с)");
        }
        long delay = attempts < 10 ? 550 : 900;
        ui.postDelayed(new Runnable() {
            @Override public void run() {
                if (loadedPad || web == null) return;
                checking = true;
                io.execute(new Runnable() {
                    @Override public void run() {
                        final boolean ok = ping();
                        ui.post(new Runnable() {
                            @Override public void run() {
                                checking = false;
                                if (ok && !loadedPad && web != null) {
                                    log("Сервер отвечает — открываю");
                                    status("Сервер отвечает — открываю…");
                                    attempts = 0;
                                    web.loadUrl(PAD_URL);
                                } else {
                                    poll();
                                }
                            }
                        });
                    }
                });
            }
        }, delay);
    }

    private boolean ping() {
        HttpURLConnection c = null;
        try {
            c = (HttpURLConnection) new URL(PING_URL).openConnection();
            c.setConnectTimeout(550);
            c.setReadTimeout(550);
            c.setUseCaches(false);
            InputStream in = c.getInputStream();
            in.close();
            return c.getResponseCode() == 200;
        } catch (Exception e) {
            return false;
        } finally {
            if (c != null) c.disconnect();
        }
    }

    private void toast(final String msg) {
        ui.post(new Runnable() {
            @Override public void run() {
                Toast.makeText(MainActivity.this, msg, Toast.LENGTH_LONG).show();
            }
        });
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode == REQ_RUN_CMD) {
            if (grantResults.length > 0 && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                log("Разрешение RUN_COMMAND получено");
                triggered = false;
                startServer(true);
            } else {
                log("Разрешение RUN_COMMAND не выдано");
                status("Без разрешения Termux автозапуск не сработает");
            }
        }
    }

    private class Bridge {
        @JavascriptInterface
        public void start() {
            ui.post(new Runnable() {
                @Override public void run() {
                    autoStarted = true;
                    urlOpenerTried = false;
                    startServer(true);
                }
            });
        }

        @JavascriptInterface
        public void retry() {
            ui.post(new Runnable() {
                @Override public void run() {
                    attempts = 0;
                    triggered = false;
                    urlOpenerTried = false;
                    offlineShown = false;
                    loadedPad = false;
                    if (web != null) web.loadUrl(PAD_URL);
                    autoStarted = true;
                    startServer(true);
                }
            });
        }

        @JavascriptInterface
        public void openTermux() {
            ui.post(new Runnable() {
                @Override public void run() {
                    try {
                        Intent i = getPackageManager().getLaunchIntentForPackage(TERMUX_PKG);
                        if (i == null) {
                            i = new Intent().setClassName(TERMUX_PKG, "com.termux.app.TermuxActivity");
                        }
                        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                        startActivity(i);
                    } catch (Throwable e) {
                        toast("Termux не найден");
                    }
                }
            });
        }

        @JavascriptInterface
        public void copyCommand() {
            ui.post(new Runnable() {
                @Override public void run() {
                    try {
                        ClipboardManager cm = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
                        if (cm != null) {
                            cm.setPrimaryClip(ClipData.newPlainText("OpenCode Mobile", MANUAL_CMD));
                            toast("Команда скопирована — вставь её в Termux");
                        }
                    } catch (Throwable e) {
                        toast("Не удалось скопировать: " + e.getMessage());
                    }
                }
            });
        }

        @JavascriptInterface
        public void openExternal() {
            ui.post(new Runnable() {
                @Override public void run() {
                    try {
                        Intent i = new Intent(Intent.ACTION_VIEW, Uri.parse(PAD_URL));
                        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                        startActivity(i);
                    } catch (Exception e) {
                        toast("Нет браузера: " + e.getMessage());
                    }
                }
            });
        }
    }

    @Override
    public void onBackPressed() {
        if (web != null && web.canGoBack()) web.goBack();
        else super.onBackPressed();
    }

    @Override
    protected void onDestroy() {
        io.shutdownNow();
        if (web != null) {
            web.destroy();
            web = null;
        }
        super.onDestroy();
    }
}
