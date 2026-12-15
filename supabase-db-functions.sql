-- ════════════════════════════════════════════════════════════════
-- ProFrio Industrial — Índices de Rendimiento y Funciones RPC
-- Base de Datos: Supabase PostgreSQL
-- ════════════════════════════════════════════════════════════════

-- 1. ÍNDICES DE RENDIMIENTO
CREATE INDEX IF NOT EXISTS idx_fi_usuario_id ON public.formularios_intervencion(usuario_id);
CREATE INDEX IF NOT EXISTS idx_fi_created_at ON public.formularios_intervencion(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_fi_estado     ON public.formularios_intervencion(estado);

CREATE INDEX IF NOT EXISTS idx_fm_usuario_id ON public.formularios_materiales(usuario_id);
CREATE INDEX IF NOT EXISTS idx_fm_created_at ON public.formularios_materiales(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_fm_estado     ON public.formularios_materiales(estado);

-- 2. FUNCIÓN: Obtener siguiente número secuencial para un formulario
CREATE OR REPLACE FUNCTION public.get_siguiente_numero(p_tabla TEXT)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_max INTEGER;
BEGIN
  IF p_tabla = 'formularios_intervencion' THEN
    SELECT COALESCE(MAX(numero), 0) + 1 INTO v_max FROM public.formularios_intervencion;
  ELSIF p_tabla = 'formularios_materiales' THEN
    SELECT COALESCE(MAX(numero), 0) + 1 INTO v_max FROM public.formularios_materiales;
  ELSE
    RAISE EXCEPTION 'Tabla no válida: %', p_tabla;
  END IF;
  RETURN v_max;
END;
$$;

-- 3. FUNCIÓN: Cambiar estado de facturación/envío ('pendiente' | 'facturado')
CREATE OR REPLACE FUNCTION public.toggle_estado_formulario(
  p_tabla TEXT,
  p_id UUID,
  p_nuevo_estado TEXT
)
RETURNS TABLE(id UUID, numero INTEGER, estado TEXT)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_is_jefe BOOLEAN := public.es_jefe();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'No autenticado';
  END IF;

  IF p_nuevo_estado NOT IN ('pendiente', 'facturado') THEN
    RAISE EXCEPTION 'Estado no válido: %. Debe ser pendiente o facturado.', p_nuevo_estado;
  END IF;

  IF p_tabla = 'formularios_intervencion' THEN
    RETURN QUERY
    UPDATE public.formularios_intervencion fi
    SET estado = p_nuevo_estado
    WHERE fi.id = p_id
      AND (v_is_jefe OR fi.usuario_id = v_uid)
    RETURNING fi.id, fi.numero, fi.estado;
  ELSIF p_tabla = 'formularios_materiales' THEN
    RETURN QUERY
    UPDATE public.formularios_materiales fm
    SET estado = p_nuevo_estado
    WHERE fm.id = p_id
      AND (v_is_jefe OR fm.usuario_id = v_uid)
    RETURNING fm.id, fm.numero, fm.estado;
  ELSE
    RAISE EXCEPTION 'Tabla no válida: %', p_tabla;
  END IF;
END;
$$;

-- 4. FUNCIÓN: Estadísticas rápidas del panel de Jefe (1 sola consulta)
CREATE OR REPLACE FUNCTION public.get_admin_dashboard_stats()
RETURNS TABLE(
  usuario_id UUID,
  nombre TEXT,
  email TEXT,
  total_intervenciones BIGINT,
  total_materiales BIGINT,
  pendientes BIGINT,
  facturados BIGINT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.es_jefe() THEN
    RAISE EXCEPTION 'Acceso denegado: solo administradores (jefe)';
  END IF;

  RETURN QUERY
  SELECT
    p.id AS usuario_id,
    p.nombre,
    p.email,
    COALESCE(fi.total_fi, 0) AS total_intervenciones,
    COALESCE(fm.total_fm, 0) AS total_materiales,
    COALESCE(fi.pend_fi, 0) + COALESCE(fm.pend_fm, 0) AS pendientes,
    COALESCE(fi.fact_fi, 0) + COALESCE(fm.fact_fm, 0) AS facturados
  FROM public.profiles p
  LEFT JOIN (
    SELECT
      f.usuario_id,
      COUNT(*) AS total_fi,
      COUNT(*) FILTER (WHERE COALESCE(f.estado, 'pendiente') = 'pendiente') AS pend_fi,
      COUNT(*) FILTER (WHERE f.estado = 'facturado') AS fact_fi
    FROM public.formularios_intervencion f
    GROUP BY f.usuario_id
  ) fi ON fi.usuario_id = p.id
  LEFT JOIN (
    SELECT
      m.usuario_id,
      COUNT(*) AS total_fm,
      COUNT(*) FILTER (WHERE COALESCE(m.estado, 'pendiente') = 'pendiente') AS pend_fm,
      COUNT(*) FILTER (WHERE m.estado = 'facturado') AS fact_fm
    FROM public.formularios_materiales m
    GROUP BY m.usuario_id
  ) fm ON fm.usuario_id = p.id
  WHERE p.rol = 'empleado'
  ORDER BY p.nombre;
END;
$$;

-- 5. FUNCIÓN: Resumen global de facturación
CREATE OR REPLACE FUNCTION public.get_resumen_facturacion()
RETURNS TABLE(
  total_formularios BIGINT,
  total_pendientes BIGINT,
  total_facturados BIGINT,
  intervenciones_pendientes BIGINT,
  materiales_pendientes BIGINT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_is_jefe BOOLEAN := public.es_jefe();
BEGIN
  RETURN QUERY
  WITH fi AS (
    SELECT estado FROM public.formularios_intervencion
    WHERE v_is_jefe OR usuario_id = v_uid
  ),
  fm AS (
    SELECT estado FROM public.formularios_materiales
    WHERE v_is_jefe OR usuario_id = v_uid
  )
  SELECT
    (SELECT COUNT(*) FROM fi) + (SELECT COUNT(*) FROM fm) AS total_formularios,
    (SELECT COUNT(*) FROM fi WHERE COALESCE(estado, 'pendiente') = 'pendiente')
      + (SELECT COUNT(*) FROM fm WHERE COALESCE(estado, 'pendiente') = 'pendiente') AS total_pendientes,
    (SELECT COUNT(*) FROM fi WHERE estado = 'facturado')
      + (SELECT COUNT(*) FROM fm WHERE estado = 'facturado') AS total_facturados,
    (SELECT COUNT(*) FROM fi WHERE COALESCE(estado, 'pendiente') = 'pendiente') AS intervenciones_pendientes,
    (SELECT COUNT(*) FROM fm WHERE COALESCE(estado, 'pendiente') = 'pendiente') AS materiales_pendientes;
END;
$$;

-- 6. FUNCIÓN: Búsqueda unificada de formularios en servidor
CREATE OR REPLACE FUNCTION public.buscar_formularios(
  p_termino TEXT DEFAULT '',
  p_tipo TEXT DEFAULT 'todos',
  p_estado TEXT DEFAULT NULL,
  p_limit INTEGER DEFAULT 50
)
RETURNS TABLE(
  id UUID,
  tipo TEXT,
  numero INTEGER,
  cliente TEXT,
  direccion TEXT,
  estado TEXT,
  usuario_id UUID,
  created_at TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_is_jefe BOOLEAN := public.es_jefe();
  v_term TEXT := '%' || COALESCE(TRIM(p_termino), '') || '%';
BEGIN
  RETURN QUERY
  SELECT * FROM (
    SELECT
      fi.id,
      'intervencion'::TEXT AS tipo,
      fi.numero,
      fi.cliente,
      fi.direccion,
      COALESCE(fi.estado, 'pendiente') AS estado,
      fi.usuario_id,
      fi.created_at
    FROM public.formularios_intervencion fi
    WHERE (p_tipo IN ('todos', 'intervencion'))
      AND (v_is_jefe OR fi.usuario_id = v_uid)
      AND (p_estado IS NULL OR COALESCE(fi.estado, 'pendiente') = p_estado)
      AND (
        v_term = '%%'
        OR COALESCE(fi.cliente, '') ILIKE v_term
        OR COALESCE(fi.direccion, '') ILIKE v_term
        OR CAST(fi.numero AS TEXT) ILIKE v_term
      )
    UNION ALL
    SELECT
      fm.id,
      'materiales'::TEXT AS tipo,
      fm.numero,
      fm.cliente,
      fm.direccion,
      COALESCE(fm.estado, 'pendiente') AS estado,
      fm.usuario_id,
      fm.created_at
    FROM public.formularios_materiales fm
    WHERE (p_tipo IN ('todos', 'materiales'))
      AND (v_is_jefe OR fm.usuario_id = v_uid)
      AND (p_estado IS NULL OR COALESCE(fm.estado, 'pendiente') = p_estado)
      AND (
        v_term = '%%'
        OR COALESCE(fm.cliente, '') ILIKE v_term
        OR COALESCE(fm.direccion, '') ILIKE v_term
        OR CAST(fm.numero AS TEXT) ILIKE v_term
      )
  ) sub
  ORDER BY sub.created_at DESC
  LIMIT GREATEST(1, LEAST(COALESCE(p_limit, 50), 500));
END;
$$;

-- 7. FUNCIÓN: Resumen de tablas para verificación de copias de seguridad
CREATE OR REPLACE FUNCTION public.obtener_resumen_backup()
RETURNS TABLE(
  tabla TEXT,
  total_registros BIGINT,
  ultimo_registro TIMESTAMPTZ
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT 'profiles'::TEXT, COUNT(*), MAX(fecha_registro) FROM public.profiles
  UNION ALL
  SELECT 'presencia'::TEXT, COUNT(*), MAX(ultima_conexion) FROM public.presencia
  UNION ALL
  SELECT 'formularios_intervencion'::TEXT, COUNT(*), MAX(created_at) FROM public.formularios_intervencion
  UNION ALL
  SELECT 'formularios_materiales'::TEXT, COUNT(*), MAX(created_at) FROM public.formularios_materiales;
$$;

-- Permisos de ejecución para usuarios autenticados
GRANT EXECUTE ON FUNCTION public.get_siguiente_numero(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.toggle_estado_formulario(TEXT, UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_admin_dashboard_stats() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_resumen_facturacion() TO authenticated;
GRANT EXECUTE ON FUNCTION public.buscar_formularios(TEXT, TEXT, TEXT, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION public.obtener_resumen_backup() TO authenticated;
