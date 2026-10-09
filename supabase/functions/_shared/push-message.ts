/** FCM payload for Android and iOS native notification delivery. */
export function buildPushMessage(
  token: string,
  title: string,
  body: string,
  link = '/',
  tag = 'groo',
  extraData: Record<string, string> = {},
) {
  return {
    token,
    data: { ...extraData, title, body, link, tag },
    android: { priority: 'HIGH', notification: { title, body, tag, sound: 'default' } },
    apns: { headers: { 'apns-push-type': 'alert', 'apns-priority': '10' },
      payload: { aps: { alert: { title, body }, sound: 'default' } } },
  };
}
