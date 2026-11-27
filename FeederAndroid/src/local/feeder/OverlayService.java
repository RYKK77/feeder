package local.feeder;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.ServiceInfo;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Outline;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.RectF;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.provider.Settings;
import android.util.DisplayMetrics;
import android.view.Gravity;
import android.view.HapticFeedbackConstants;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.ViewOutlineProvider;
import android.view.WindowManager;
import android.widget.Toast;

import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import org.json.JSONObject;

/** Global floating round button: one tap dispenses 1 portion. */
public class OverlayService extends Service {
    static volatile boolean running = false;
    static final String ACTION_STOP = "local.feeder.STOP_OVERLAY";
    private static final String CHANNEL = "overlay";
    private static final long COOLDOWN_MS = 5000;

    private WindowManager wm;
    private FeedButton button;
    private WindowManager.LayoutParams lp;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService pool = Executors.newSingleThreadExecutor();
    private SharedPreferences prefs;

    static void start(Context ctx) {
        ctx.startForegroundService(new Intent(ctx, OverlayService.class));
    }

    static void stop(Context ctx) {
        ctx.stopService(new Intent(ctx, OverlayService.class));
    }

    @Override public IBinder onBind(Intent i) { return null; }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null && ACTION_STOP.equals(intent.getAction())) {
            stopSelf();
            return START_NOT_STICKY;
        }
        startInForeground();
        if (button == null) {
            if (!Settings.canDrawOverlays(this)) {
                Toast.makeText(this, "没有悬浮窗权限", Toast.LENGTH_LONG).show();
                stopSelf();
                return START_NOT_STICKY;
            }
            showButton();
        }
        running = true;
        return START_STICKY;
    }

    private void startInForeground() {
        NotificationManager nm = getSystemService(NotificationManager.class);
        nm.createNotificationChannel(
                new NotificationChannel(CHANNEL, "悬浮喂食按钮", NotificationManager.IMPORTANCE_LOW));
        PendingIntent stop = PendingIntent.getService(this, 1,
                new Intent(this, OverlayService.class).setAction(ACTION_STOP),
                PendingIntent.FLAG_IMMUTABLE);
        PendingIntent open = PendingIntent.getActivity(this, 2,
                new Intent(this, MainActivity.class), PendingIntent.FLAG_IMMUTABLE);
        Notification n = new Notification.Builder(this, CHANNEL)
                .setSmallIcon(R.drawable.ic_paw)
                .setContentTitle("悬浮喂食按钮已开启")
                .setContentText("点按钮喂 1 份，拖动可移动位置")
                .setContentIntent(open)
                .setOngoing(true)
                .addAction(new Notification.Action.Builder(null, "关闭悬浮窗", stop).build())
                .build();
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
        } else {
            startForeground(1, n);
        }
    }

    private void showButton() {
        wm = getSystemService(WindowManager.class);
        prefs = getSharedPreferences("overlay", MODE_PRIVATE);
        DisplayMetrics dm = getResources().getDisplayMetrics();
        int size = Math.round(64 * dm.density);

        button = new FeedButton(this);
        lp = new WindowManager.LayoutParams(size, size,
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
                PixelFormat.TRANSLUCENT);
        lp.gravity = Gravity.TOP | Gravity.START;
        lp.x = prefs.getInt("x", dm.widthPixels - size - Math.round(12 * dm.density));
        lp.y = prefs.getInt("y", dm.heightPixels / 2);
        clamp();
        button.setOnTouchListener(new DragOrTap());
        wm.addView(button, lp);
    }

    private void clamp() {
        DisplayMetrics dm = getResources().getDisplayMetrics();
        lp.x = Math.max(0, Math.min(lp.x, dm.widthPixels - lp.width));
        lp.y = Math.max(0, Math.min(lp.y, dm.heightPixels - lp.height));
    }

    /** Drag moves the button; a tap without movement feeds. */
    private final class DragOrTap implements View.OnTouchListener {
        private float downX, downY;
        private int startX, startY;
        private boolean dragging;
        private final int slop = ViewConfiguration.get(OverlayService.this).getScaledTouchSlop();

        @Override
        public boolean onTouch(View v, MotionEvent e) {
            switch (e.getActionMasked()) {
                case MotionEvent.ACTION_DOWN:
                    downX = e.getRawX(); downY = e.getRawY();
                    startX = lp.x; startY = lp.y;
                    dragging = false;
                    button.setPressed(true);
                    return true;
                case MotionEvent.ACTION_MOVE:
                    float dx = e.getRawX() - downX, dy = e.getRawY() - downY;
                    if (!dragging && Math.hypot(dx, dy) > slop) dragging = true;
                    if (dragging) {
                        lp.x = startX + Math.round(dx);
                        lp.y = startY + Math.round(dy);
                        clamp();
                        wm.updateViewLayout(button, lp);
                    }
                    return true;
                case MotionEvent.ACTION_UP:
                    button.setPressed(false);
                    if (dragging) {
                        snapToEdge();
                    } else {
                        feed();
                    }
                    return true;
                case MotionEvent.ACTION_CANCEL:
                    button.setPressed(false);
                    return true;
            }
            return false;
        }
    }

    private void snapToEdge() {
        DisplayMetrics dm = getResources().getDisplayMetrics();
        int margin = Math.round(8 * dm.density);
        lp.x = lp.x + lp.width / 2 < dm.widthPixels / 2 ? margin : dm.widthPixels - lp.width - margin;
        clamp();
        wm.updateViewLayout(button, lp);
        prefs.edit().putInt("x", lp.x).putInt("y", lp.y).apply();
    }

    private void feed() {
        if (button.state != FeedButton.IDLE) return; // busy or cooling down: ignore extra taps
        button.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);
        button.setState(FeedButton.SENDING);
        pool.execute(() -> {
            String err = null;
            try {
                JSONObject r = Tuya.load(this).feed(1);
                if (!r.optBoolean("success")) err = r.optInt("code") + " " + r.optString("msg");
            } catch (Exception e) {
                err = e.getMessage();
            }
            final String error = err;
            main.post(() -> {
                if (button == null) return;
                if (error == null) {
                    button.setState(FeedButton.DONE);
                    button.performHapticFeedback(HapticFeedbackConstants.CONFIRM);
                    Toast.makeText(this, "已下发：喂食 1 份", Toast.LENGTH_SHORT).show();
                } else {
                    button.setState(FeedButton.FAILED);
                    Toast.makeText(this, "喂食失败：" + error, Toast.LENGTH_LONG).show();
                }
                main.postDelayed(() -> { if (button != null) button.setState(FeedButton.IDLE); },
                        error == null ? COOLDOWN_MS : 2500);
            });
        });
    }

    @Override
    public void onDestroy() {
        running = false;
        main.removeCallbacksAndMessages(null);
        if (button != null && wm != null) wm.removeView(button);
        button = null;
        pool.shutdownNow();
        super.onDestroy();
    }

    /** Round orange button with a paw; changes colour while sending / after the result. */
    static final class FeedButton extends View {
        static final int IDLE = 0, SENDING = 1, DONE = 2, FAILED = 3;
        int state = IDLE;
        private final Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint fg = new Paint(Paint.ANTI_ALIAS_FLAG);

        FeedButton(Context c) {
            super(c);
            setElevation(6 * c.getResources().getDisplayMetrics().density);
            setOutlineProvider(new ViewOutlineProvider() {
                @Override public void getOutline(View v, Outline o) { o.setOval(0, 0, v.getWidth(), v.getHeight()); }
            });
            fg.setColor(Color.WHITE);
            fg.setTextAlign(Paint.Align.CENTER);
            fg.setFakeBoldText(true);
            setContentDescription("喂 1 份");
        }

        void setState(int s) { state = s; invalidate(); }

        @Override
        public void setPressed(boolean p) { super.setPressed(p); invalidate(); }

        @Override
        protected void onDraw(Canvas c) {
            float w = getWidth(), h = getHeight(), r = Math.min(w, h) / 2f;
            float ringW = r * 0.13f;
            int color, ring;
            switch (state) {
                case SENDING: color = 0xFFB39A86; ring = 0xFFE7DDD3; break;
                case DONE:    color = 0xFF5E8C6A; ring = 0xFFDDEADF; break;
                case FAILED:  color = 0xFFB3402F; ring = 0xFFF2D2CC; break;
                default:      color = isPressed() ? 0xFFA94F18 : 0xFFC8601F; ring = 0xFFF8D9BF;
            }
            fill.setColor(ring);
            c.drawCircle(w / 2, h / 2, r, fill);
            fill.setColor(color);
            c.drawCircle(w / 2, h / 2, r - ringW, fill);
            if (state == IDLE || state == SENDING) {
                drawPaw(c, w / 2, h / 2 - r * 0.16f, r * 0.62f);
                fg.setTextSize(r * 0.30f);
                c.drawText(state == SENDING ? "…" : "1 份", w / 2, h / 2 + r * 0.52f, fg);
            } else {
                fg.setTextSize(r * 0.9f);
                String t = state == DONE ? "✓" : "!";
                c.drawText(t, w / 2, h / 2 - (fg.descent() + fg.ascent()) / 2, fg);
            }
        }

        private void drawPaw(Canvas c, float cx, float cy, float r) {
            float s = r / 24f; // paw drawn on the same 48-unit grid as ic_paw.xml
            c.drawOval(new RectF(cx - 10 * s, cy + 0 * s, cx + 10 * s, cy + 14 * s), fg);
            float[][] toes = {{-9, -2.5f, 3.2f, 4}, {9, -2.5f, 3.2f, 4}, {-4, -11.5f, 3.4f, 4.3f}, {4, -11.5f, 3.4f, 4.3f}};
            for (float[] t : toes) {
                c.drawOval(new RectF(cx + (t[0] - t[2]) * s, cy + (t[1] - t[3]) * s,
                        cx + (t[0] + t[2]) * s, cy + (t[1] + t[3]) * s), fg);
            }
        }
    }
}
