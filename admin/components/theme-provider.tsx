"use client";

import { ThemeProvider as NextThemes } from "next-themes";

/**
 * Follows the OS appearance, and keeps following it — switching macOS to dark
 * repaints the open tab, no reload.
 *
 * Class-based rather than a bare `prefers-color-scheme` media query because
 * shadcn's chart component hardcodes `.dark` as the selector it emits series
 * colours under (`THEMES = { light: "", dark: ".dark" }`). With a media query
 * the page would go dark while every chart line stayed on its light-surface
 * hue.
 *
 * There is no toggle on purpose — the ask was "match the desktop". Adding one
 * later is just a `useTheme().setTheme` button; nothing here needs to change.
 */
export function ThemeProvider({ children }: { children: React.ReactNode }) {
  return (
    <NextThemes
      attribute="class"
      defaultTheme="system"
      enableSystem
      // Suppresses the cross-fade that would otherwise animate every colour on
      // the page when the OS flips.
      disableTransitionOnChange
    >
      {children}
    </NextThemes>
  );
}
