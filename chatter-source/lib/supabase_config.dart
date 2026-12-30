class SupabaseConfig {
  // Public client configuration. Never put a service-role key in a client app.
  static const url = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://visodbhjpxwhmwufyspx.supabase.co',
  );
  static const publishableKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: 'sb_publishable_Nnx_aXYEKnphuDCji_8l_A_4gVssmmH',
  );
}
