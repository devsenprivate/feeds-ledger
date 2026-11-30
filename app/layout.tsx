import type { Metadata, Viewport } from 'next';
import { Inter } from 'next/font/google';
import './globals.css';
import ThemeProvider from '@/components/theme-provider';
import VersionBadge from '@/components/version-badge';

const inter = Inter({ subsets: ['latin'] });

export const metadata: Metadata = {
  title: 'Feeds Ledger',
  description: 'Feed cooperative transaction and batch management system',
  manifest: '/manifest.json',
  appleWebApp: {
    capable: true,
    statusBarStyle: 'black-translucent',
    title: 'Feeds Ledger',
  },
  formatDetection: { telephone: false },
  icons: {
    icon: '/api/icons/32',
    apple: '/api/icons/180',
  },
};

export const viewport: Viewport = {
  themeColor: '#166534',
  width: 'device-width',
  initialScale: 1,
  maximumScale: 1,
  userScalable: false,
};

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="en" suppressHydrationWarning>
      <body className={`${inter.className} bg-gray-50 dark:bg-gray-900 min-h-screen`}>
        <ThemeProvider>{children}</ThemeProvider>
        <VersionBadge />
      </body>
    </html>
  );
}
