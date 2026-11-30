// Small version label fixed to the bottom-right of every page. Values are
// baked in at build time by next.config.js (package.json version + git commit).
const version = process.env.NEXT_PUBLIC_APP_VERSION;
const commit = process.env.NEXT_PUBLIC_APP_COMMIT;

export default function VersionBadge() {
  if (!version) return null;
  return (
    <div
      className="pointer-events-none fixed bottom-2 right-2 z-30 select-none rounded-full border border-gray-200 bg-white/85 px-2.5 py-0.5 text-[11px] font-medium text-gray-500 shadow-sm backdrop-blur dark:border-gray-700 dark:bg-gray-800/85 dark:text-gray-400 print:hidden"
      style={{ marginBottom: 'env(safe-area-inset-bottom)' }}
      title={commit ? `Version ${version}, build ${commit}` : `Version ${version}`}
    >
      v{version}
      {commit && <span className="ml-1 opacity-70">· {commit}</span>}
    </div>
  );
}
