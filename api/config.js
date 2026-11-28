/**
 * Vercel Serverless Function — /api/config
 *
 * Returns ONLY the publishable (public) Supabase configuration.
 * Never returns service role key, database password, or any secret.
 *
 * Required Vercel Environment Variables:
 *   SUPABASE_URL                — e.g. https://xxxx.supabase.co
 *   SUPABASE_PUBLISHABLE_KEY    — the anon / publishable key
 */
module.exports = function handler(req, res) {
  // Only allow GET
  if (req.method !== 'GET') {
    res.setHeader('Allow', 'GET');
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const url = process.env.SUPABASE_URL;
  const key = process.env.SUPABASE_PUBLISHABLE_KEY;

  if (!url || !key) {
    console.error('[api/config] Missing SUPABASE_URL or SUPABASE_PUBLISHABLE_KEY environment variables');
    return res.status(500).json({
      error: 'Server configuration incomplete. Contact the administrator.'
    });
  }

  res.setHeader('Content-Type', 'application/json');
  res.setHeader('Cache-Control', 'public, max-age=300, s-maxage=600');
  res.setHeader('X-Content-Type-Options', 'nosniff');

  return res.status(200).json({
    SUPABASE_URL: url,
    SUPABASE_PUBLISHABLE_KEY: key
  });
};
