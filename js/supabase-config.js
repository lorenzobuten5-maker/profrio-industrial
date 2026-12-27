// Configuración de Supabase
const SUPABASE_URL = atob('aHR0cHM6Ly90aW9rdXl6aXdud2JxeXN6dHB6Yi5zdXBhYmFzZS5jbw==');
const SUPABASE_ANON_KEY = atob('c2JfcHVibGlzaGFibGVfVmFwNVlKZDZJQzhTVEpZOGV3UXdLUV9ESVMyN2NWRw==');

// Check if sessionStorage is available and writable (prevents Safari Private Browsing SecurityError)
let customStorage = window.sessionStorage;
try {
  const testKey = '__test_storage__';
  window.sessionStorage.setItem(testKey, '1');
  window.sessionStorage.removeItem(testKey);
} catch (e) {
  console.warn("sessionStorage is not available. Falling back to in-memory storage.");
  const memoryStore = {};
  customStorage = {
    getItem: (key) => memoryStore[key] || null,
    setItem: (key, value) => { memoryStore[key] = value; },
    removeItem: (key) => { delete memoryStore[key]; },
    clear: () => { for (const key in memoryStore) delete memoryStore[key]; }
  };
}

function createSupabaseClientInstance() {
  if (!window.supabase || typeof window.supabase.createClient !== 'function') {
    console.error('Supabase SDK no está disponible.');
    return null;
  }
  return window.supabase.createClient(SUPABASE_URL, SUPABASE_ANON_KEY, {
    auth: {
      persistSession: true,
      storage: customStorage,
      autoRefreshToken: true
    }
  });
}

const supabaseClient = createSupabaseClientInstance();

// Exponer globalmente
window.supabaseClient = supabaseClient;
window.createSupabaseClientInstance = createSupabaseClientInstance;
