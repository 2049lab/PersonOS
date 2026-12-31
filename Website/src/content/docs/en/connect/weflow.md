---
title: Save WeChat messages with WeFlow
description: Import a chat once or sync selected conversations from WeFlow. Find messages by text, sender or group name.
---

Who offered to bring masking tape for Saturday’s volunteer shift? If the group is already visible in WeFlow Lite, you can import just that chat. Turn on automatic sync if you want to keep new messages too.

Both options let you search message text and see who sent it and when. PersonOS skips photos, videos and other attachments. Auto Sync also keeps the original message data from WeFlow, including any existing voice transcripts.

**Chat records are stored unencrypted on this Mac.** Anyone who can read those files can see their contents. Only save chats you have permission to keep.

## Import one group

1. In WeFlow Lite, select the group under **导出消息** (Export Messages). Choose **JSON 数据** (JSON v1) and deselect attachments. Include only private and group chats from one account. Leave out official accounts.
2. In the PersonOS timeline, click **导入** (Import) and choose **聊天与通信 → 微信** (Chats and Messages → WeChat). Click **选择导出资料…** (Choose Export), select **the entire folder from this export** and click **预览** (Preview).
3. Check the number of chats and new messages. Click **导入**, then **查看本机导入的微信消息** (View Imported WeChat Messages). Search for a word from the chat, such as `tape`. The results show the group, sender, time and message.

A one-time import needs no app credential and leaves sync off. To add more messages later, export and import the chat again. For the same account, PersonOS skips identical messages and keeps older messages missing from the new export.

## Keep this group up to date

Run WeFlow Lite on the same Mac. If your version lacks **数据集成中心** (Data Integration Center), use the one-time import above.

1. Choose the right WeChat account in WeFlow. Open **数据集成中心**, click **开启服务** (Start Service), then **添加应用** (Add App). Name the app `PersonOS` and keep the three default permissions. Allow only this group, check the message dates and expiry, then click **创建授权 → 复制凭据** to grant access and copy the app credential.
2. In PersonOS, search for `WeFlow` in [**连接器** (Connectors)](../hub/). Open **连接设置 → 自动同步** (Connection Settings → Auto Sync). Check that the port number matches WeFlow’s and click **检测** (Check). Once the check succeeds, paste the app credential and click **连接** (Connect). PersonOS stores it in this Mac’s Keychain.
3. So far, PersonOS has only read the account details and chat list. Enable **群聊** (Group Chats), check that the group isn’t excluded in **会话管理** (Manage Chats), then click **开启同步** (Start Sync). On the first sync, PersonOS reads older messages in batches, within the limits you set.
4. When **上次同步** (Last Sync) updates, click **查看消息** (View Messages) and search for the group or a phrase. PersonOS checks regular chats every five minutes and prioritizes starred chats every minute.

## If a message is missing

**本机导入** (Local Import) and **自动同步** (Auto Sync) have separate message lists. Open **查看消息** under the option you used.

If the group is missing from Auto Sync, unlock WeFlow and check the account, allowed chats and dates. In **会话管理**, click **刷新目录** (Refresh List). PersonOS can’t read messages that are only on your phone and don’t appear in WeFlow.

## Stop syncing

Click **暂停同步** (Pause Sync) for a temporary break. To remove access, click **断开连接** (Disconnect) to clear the local credential, then revoke PersonOS access in WeFlow. Saved messages stay on this Mac. Deleting or recalling a message in WeChat may leave the local copy intact.
