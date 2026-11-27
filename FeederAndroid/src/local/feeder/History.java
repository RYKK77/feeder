package local.feeder;

import android.app.job.JobInfo;
import android.app.job.JobParameters;
import android.app.job.JobScheduler;
import android.app.job.JobService;
import android.content.ComponentName;
import android.content.Context;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;

import org.json.JSONArray;
import org.json.JSONObject;

/**
 * Local feed archive. The cloud keeps only ~7 days of report logs, so each sync merges
 * them into filesDir/feed_history.json (same format and rules as feeder.py on the Mac).
 */
final class History {
    private static final long DAY = 86_400_000L;
    private static final long MANUAL_WINDOW_MS = 60_000L;

    private static File file(Context c) { return new File(c.getFilesDir(), "feed_history.json"); }

    /** Drop the archive (used when the account or device changes). */
    static synchronized void reset(Context c) { file(c).delete(); }

    static synchronized JSONObject load(Context c) {
        try (FileInputStream in = new FileInputStream(file(c))) {
            byte[] b = new byte[(int) file(c).length()];
            int off = 0;
            for (int n; off < b.length && (n = in.read(b, off, b.length - off)) > 0; ) off += n;
            return new JSONObject(new String(b, StandardCharsets.UTF_8));
        } catch (Exception e) {
            try { return new JSONObject().put("records", new JSONArray()).put("synced_at", 0); }
            catch (Exception never) { throw new RuntimeException(never); }
        }
    }

    private static void fetchWindow(Tuya t, long start, long end, List<JSONObject> out) throws Exception {
        TreeMap<String, String> q = new TreeMap<>();
        q.put("codes", "feed_report,manual_feed");
        q.put("start_time", String.valueOf(start));
        q.put("end_time", String.valueOf(end));
        q.put("size", "100");
        JSONObject r = t.call("GET", "/v2.0/cloud/thing/" + t.deviceId + "/report-logs", q, null);
        if (!r.optBoolean("success")) throw new Exception("读取记录失败: " + r.optInt("code") + " " + r.optString("msg"));
        JSONObject res = r.optJSONObject("result");
        if (res == null) return;
        if (res.optBoolean("has_more") && end - start > 3_600_000L) { // too many: split the window
            long mid = (start + end) / 2;
            fetchWindow(t, start, mid, out);
            fetchWindow(t, mid + 1, end, out);
            return;
        }
        JSONArray logs = res.optJSONArray("logs");
        for (int i = 0; logs != null && i < logs.length(); i++) out.add(logs.getJSONObject(i));
    }

    static synchronized JSONObject sync(Context c, Tuya t) throws Exception {
        long end = System.currentTimeMillis();
        List<JSONObject> logs = new ArrayList<>();
        for (int i = 0; i < 4; i++) { // 8 days in 2-day windows
            fetchWindow(t, end - (i + 1) * 2 * DAY, end - i * 2 * DAY - (i == 0 ? 0 : 1), logs);
        }
        List<Long> manual = new ArrayList<>();
        for (JSONObject l : logs) if ("manual_feed".equals(l.optString("code"))) manual.add(l.getLong("event_time"));

        TreeMap<Long, JSONObject> merged = new TreeMap<>();
        JSONArray old = load(c).optJSONArray("records");
        for (int i = 0; old != null && i < old.length(); i++) {
            JSONObject r = old.getJSONObject(i);
            merged.put(r.getLong("t"), r);
        }
        for (JSONObject l : logs) {
            if (!"feed_report".equals(l.optString("code"))) continue;
            long ts = l.getLong("event_time");
            int n;
            try { n = Integer.parseInt(l.optString("value")); } catch (NumberFormatException e) { continue; }
            String src = "unknown";
            for (long m : manual) if (ts - m >= 0 && ts - m <= MANUAL_WINDOW_MS) { src = "manual"; break; }
            merged.put(ts, new JSONObject().put("t", ts).put("n", n).put("src", src));
        }
        JSONArray recs = new JSONArray();
        for (Map.Entry<Long, JSONObject> e : merged.entrySet()) recs.put(e.getValue());
        JSONObject out = new JSONObject().put("records", recs).put("synced_at", end);

        File tmp = new File(c.getFilesDir(), "feed_history.json.tmp");
        try (FileOutputStream o = new FileOutputStream(tmp)) { o.write(out.toString().getBytes(StandardCharsets.UTF_8)); }
        if (!tmp.renameTo(file(c))) throw new Exception("保存记录失败");
        return out;
    }

    /** Periodic background sync so the archive has no gaps when the app isn't opened for a week. */
    static void schedule(Context c) {
        JobScheduler js = c.getSystemService(JobScheduler.class);
        if (js.getPendingJob(Job.ID) != null) return;
        js.schedule(new JobInfo.Builder(Job.ID, new ComponentName(c, Job.class))
                .setPeriodic(12 * 3_600_000L)
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .setPersisted(true)
                .build());
    }

    public static final class Job extends JobService {
        static final int ID = 42;
        private Thread worker;

        @Override
        public boolean onStartJob(JobParameters p) {
            worker = new Thread(() -> {
                boolean retry = false;
                try { sync(this, Tuya.load(this)); } catch (Exception e) { retry = true; }
                jobFinished(p, retry);
            });
            worker.start();
            return true;
        }

        @Override
        public boolean onStopJob(JobParameters p) {
            if (worker != null) worker.interrupt();
            return true;
        }
    }
}
