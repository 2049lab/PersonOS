---
title: Sync Apple Health
description: Allow access to steps only, check the source of a record on iPhone, and choose whether to keep or clear a Mac copy.
---

Did your phone or watch record yesterday evening’s steps? Start by letting PersonOS read just your steps on iPhone. **Sync to Mac** is optional and off by default.

## Check a record on iPhone

1. Follow [Pair an iPhone](../iphone/) to build the iPhone app from source. Mac Preview 4 does not include the iPhone app. Skip pairing if you only want to view records on your phone.
2. In PersonOS, tap the filter at the top left of **记录** (Records). Choose **Apple 健康 → 连接 Apple 健康** (Connect Apple Health). On the system permission screen, allow read access only to **Steps**.
3. Back in **Apple 健康**, under **健康记录** (Health Records), tap **活动与训练 → 步数** (Activity and Workouts → Steps). Open a record to see its time and source. The phone shows up to 30 recent entries.

If the list is empty, check that the Health app on your iPhone has step records. Tap your profile picture, then **Apps → PersonOS** to check read access.

## Find the same record on Mac

After pairing, connect both devices to the same local network and open PersonOS on each. On the iPhone’s **Apple 健康** screen, check the Mac name and turn on **同步到 Mac** (Sync to Mac). The first sync includes the full history of every type you allowed. Keep PersonOS in the foreground on your phone. It checks again about three minutes after each successful sync. Tap **立即同步** (Sync Now) to check sooner.

On Mac, search for **Apple Health** under **Connectors**. Once the first record arrives, click **View Records** (查看记录), select **步数** (Steps) and match the time and source. The Mac groups records by UTC date, so check the adjacent day for entries near midnight.

PersonOS encrypts synced records separately on your Mac. It excludes them from general search, memory, AI access and cloud sync.

## Pause or delete

- To pause transfers, turn off **同步到 Mac** on iPhone. Existing records stay on your Mac.
- To stop reading, tap **断开 Apple 健康** (Disconnect Apple Health) on iPhone. To revoke system permissions, change them in the Health app.
- To remove all synced health records from your Mac, open **Apple Health** in PersonOS and choose **Clear Local Copy → Clear** (清除本机副本 → 清除). Your Apple Health originals stay intact. To sync again, turn sync back on from your phone.

## Use Mac Preview 4 on its own

If you have an Apple Health export, you can [import it manually](../../guide/import/). On Mac, choose **导入 → 资料与记录 → 健康记录** (Import → Documents and Records → Health Records). Select the number of days and metrics, choose the unzipped `export.xml`, then preview before importing. Daily summaries appear as regular timeline entries. **Clear Local Copy** leaves these summaries in place.
