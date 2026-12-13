// Retirement worker kept at the original URL so existing registrations update.
// Native Android/iOS push is handled by Firebase Messaging in the app.
self.addEventListener('install', (event) => {
    event.waitUntil(self.skipWaiting());
});
self.addEventListener('activate', (event) => {
    event.waitUntil((async () => {
        // Only this worker's subscription and registration are affected.
        // Failure to unsubscribe must not leave the obsolete worker registered.
        try {
            const subscription = await self.registration.pushManager.getSubscription();
            if (subscription) await subscription.unsubscribe();
        } finally {
            await self.registration.unregister();
        }
    })());
});
