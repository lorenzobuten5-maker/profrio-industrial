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

-- ════════════════════════════════════════════════════════════════
-- 8. VISTA PARA POWER BI (Columnas ordenadas, texto limpio, sin blobs base64)
-- ════════════════════════════════════════════════════════════════
DROP VIEW IF EXISTS public.vw_powerbi_formularios CASCADE;

CREATE VIEW public.vw_powerbi_formularios AS
WITH base AS (
  SELECT
    fi.id,
    'Intervención'::TEXT AS tipo,
    fi.numero,
    fi.usuario_id,
    TRIM(COALESCE(fi.cliente, 'Sin cliente')) AS cliente,
    TRIM(COALESCE(fi.direccion, '')) AS direccion,
    TRIM(COALESCE(fi.tipo_servicio, 'General')) AS subtipo_servicio,
    0::NUMERIC AS monto_total,
    CASE WHEN fi.estado = 'facturado' THEN 'Facturado' ELSE 'Pendiente' END AS estado,
    COALESCE(jsonb_array_length(fi.fotos), 0) AS cantidad_fotos,
    fi.created_at,
    (fi.created_at AT TIME ZONE 'America/Santo_Domingo') AS fecha_local
  FROM public.formularios_intervencion fi
  UNION ALL
  SELECT
    fm.id,
    CASE WHEN fm.tipo_solicitud = 'suministro' THEN 'Suministro' ELSE 'Materiales' END AS tipo,
    fm.numero,
    fm.usuario_id,
    TRIM(COALESCE(fm.cliente, 'Sin cliente')) AS cliente,
    TRIM(COALESCE(fm.direccion, '')) AS direccion,
    TRIM(COALESCE(fm.tipo_solicitud, 'pedido')) AS subtipo_servicio,
    COALESCE(fm.total, 0)::NUMERIC AS monto_total,
    CASE WHEN fm.estado = 'facturado' THEN 'Facturado' ELSE 'Pendiente' END AS estado,
    COALESCE(jsonb_array_length(fm.fotos), 0) AS cantidad_fotos,
    fm.created_at,
    (fm.created_at AT TIME ZONE 'America/Santo_Domingo') AS fecha_local
  FROM public.formularios_materiales fm
)
SELECT
  b.numero,
  b.tipo,
  b.fecha_local::DATE AS fecha,
  TO_CHAR(b.fecha_local, 'HH24:MI') AS hora,
  TRIM(COALESCE(p.nombre, 'Sin nombre')) AS tecnico,
  b.cliente,
  b.estado,
  b.monto_total,
  b.subtipo_servicio,
  CASE
    WHEN EXTRACT(HOUR FROM b.fecha_local) < 12 THEN 'Mañana (00-11h)'
    WHEN EXTRACT(HOUR FROM b.fecha_local) < 18 THEN 'Tarde (12-17h)'
    ELSE 'Noche (18-23h)'
  END AS franja_horaria,
  CASE EXTRACT(ISODOW FROM b.fecha_local)::INTEGER
    WHEN 1 THEN 'Lunes'
    WHEN 2 THEN 'Martes'
    WHEN 3 THEN 'Miércoles'
    WHEN 4 THEN 'Jueves'
    WHEN 5 THEN 'Viernes'
    WHEN 6 THEN 'Sábado'
    WHEN 7 THEN 'Domingo'
  END AS dia_semana,
  TO_CHAR(b.fecha_local, 'YYYY-MM') || ' (' ||
    CASE EXTRACT(MONTH FROM b.fecha_local)::INTEGER
      WHEN 1 THEN 'Ene' WHEN 2 THEN 'Feb' WHEN 3 THEN 'Mar'
      WHEN 4 THEN 'Abr' WHEN 5 THEN 'May' WHEN 6 THEN 'Jun'
      WHEN 7 THEN 'Jul' WHEN 8 THEN 'Ago' WHEN 9 THEN 'Sep'
      WHEN 10 THEN 'Oct' WHEN 11 THEN 'Nov' WHEN 12 THEN 'Dic'
    END || ')' AS periodo_mes,
  b.cantidad_fotos,
  b.direccion,
  TRIM(COALESCE(p.email, '')) AS tecnico_email,
  EXTRACT(YEAR FROM b.fecha_local)::INTEGER AS anio,
  EXTRACT(MONTH FROM b.fecha_local)::INTEGER AS mes,
  EXTRACT(HOUR FROM b.fecha_local)::INTEGER AS hora_numero,
  b.created_at,
  b.id
FROM base b
LEFT JOIN public.profiles p ON p.id = b.usuario_id;

-- 9. FUNCIÓN: Reporte mensual estructurado por técnico y tipo
CREATE OR REPLACE FUNCTION public.generar_reporte_mensual(
  p_anio INTEGER DEFAULT NULL,
  p_mes INTEGER DEFAULT NULL
)
RETURNS TABLE(
  periodo_mes TEXT,
  tecnico TEXT,
  tecnico_email TEXT,
  tipo TEXT,
  total_formularios BIGINT,
  pendientes BIGINT,
  facturados BIGINT,
  monto_total NUMERIC,
  primera_hora TEXT,
  ultima_hora TEXT,
  hora_promedio TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_now TIMESTAMP := (NOW() AT TIME ZONE 'America/Santo_Domingo');
  v_anio INTEGER := COALESCE(p_anio, EXTRACT(YEAR FROM v_now)::INTEGER);
  v_mes  INTEGER := COALESCE(p_mes,  EXTRACT(MONTH FROM v_now)::INTEGER);
BEGIN
  RETURN QUERY
  SELECT
    v.periodo_mes,
    v.tecnico,
    v.tecnico_email,
    v.tipo,
    COUNT(*) AS total_formularios,
    COUNT(*) FILTER (WHERE v.estado = 'Pendiente') AS pendientes,
    COUNT(*) FILTER (WHERE v.estado = 'Facturado') AS facturados,
    COALESCE(SUM(v.monto_total), 0)::NUMERIC AS monto_total,
    MIN(v.hora) AS primera_hora,
    MAX(v.hora) AS ultima_hora,
    LPAD(FLOOR(AVG(v.hora_numero))::INTEGER::TEXT, 2, '0') || ':' ||
      LPAD(ROUND((AVG(v.hora_numero) - FLOOR(AVG(v.hora_numero))) * 60)::INTEGER::TEXT, 2, '0') AS hora_promedio
  FROM public.vw_powerbi_formularios v
  WHERE v.anio = v_anio AND v.mes = v_mes
  GROUP BY v.periodo_mes, v.tecnico, v.tecnico_email, v.tipo
  ORDER BY total_formularios DESC, v.tecnico, v.tipo;
END;
$$;

-- 10. FUNCIÓN: Exportar detalle limpio para Power BI (mes específico o histórico completo)
CREATE OR REPLACE FUNCTION public.exportar_detalle_powerbi(
  p_anio INTEGER DEFAULT NULL,
  p_mes INTEGER DEFAULT NULL
)
RETURNS SETOF public.vw_powerbi_formularios
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT *
  FROM public.vw_powerbi_formularios v
  WHERE (p_anio IS NULL OR v.anio = p_anio)
    AND (p_mes IS NULL OR v.mes = p_mes)
  ORDER BY v.created_at DESC;
$$;

GRANT SELECT ON public.vw_powerbi_formularios TO authenticated;
GRANT EXECUTE ON FUNCTION public.generar_reporte_mensual(INTEGER, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION public.exportar_detalle_powerbi(INTEGER, INTEGER) TO authenticated;

