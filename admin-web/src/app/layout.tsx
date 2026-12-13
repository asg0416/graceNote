import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  metadataBase: new URL("https://admin.gracenote.io.kr"),
  title: "그루 Admin",
  description: "그루 교회 관리 시스템 - 효율적인 성도 관리를 위해",
  icons: {
    icon: "/favicon.png",
  },
  openGraph: {
    title: "그루 Admin",
    description: "그루 교회 관리 시스템 - 효율적인 성도 관리를 위해",
    url: "https://admin.gracenote.io.kr",
    siteName: "그루 Admin",
    images: [
      {
        url: "/ogImg.png?v=groo3",
        width: 1200,
        height: 630,
      },
    ],
    locale: "ko_KR",
    type: "website",
  },
  twitter: {
    card: "summary_large_image",
    title: "그루 Admin",
    description: "그루 교회 관리 시스템 - 효율적인 성도 관리를 위해",
    images: ["/ogImg.png?v=groo3"],
  },
};

import { ThemeProvider } from "@/components/ThemeProvider";
import SidebarWrapper from "@/components/SidebarWrapper";
import { DialogProvider } from "@/components/DialogProvider";

export default function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  const isDevProject = process.env.NEXT_PUBLIC_SUPABASE_URL?.includes('eftdf') ?? false;
  const showDevToolLink = isDevProject && process.env.NODE_ENV !== 'production';

  return (
    <html lang="ko" suppressHydrationWarning>
      <body
        className="antialiased font-sans transition-colors duration-300"
      >
        <ThemeProvider
          attribute={["class", "data-groo-theme"]}
          defaultTheme="system"
          enableSystem
          disableTransitionOnChange
        >
          <DialogProvider>
            <SidebarWrapper>{children}</SidebarWrapper>
          </DialogProvider>

          {isDevProject && (
            showDevToolLink ? (
              <a
                href="/dev-tools/social-auth"
                className="fixed bottom-4 right-4 z-50 hidden rounded-full border-2 border-white/20 bg-red-500/90 px-4 py-1.5 text-sm font-bold text-white shadow-lg hover:bg-red-400 sm:block"
              >
                DEV MODE
              </a>
            ) : (
              <div className="fixed bottom-4 right-4 z-50 hidden rounded-full border-2 border-white/20 bg-red-500/90 px-4 py-1.5 text-sm font-bold text-white shadow-lg sm:block">
                DEV MODE
              </div>
            )
          )}
        </ThemeProvider>
      </body>
    </html>
  );
}
