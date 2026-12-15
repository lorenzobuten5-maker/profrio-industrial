# Guía rápida: Conectar Power BI Desktop a ProFrio Industrial

## 1. Conectar el Dataset (1 clic)
1. Abre **Power BI Desktop**.
2. Haz clic en **Obtener datos → Texto/CSV**.
3. Selecciona el archivo:
   `c:\Users\DELL\OneDrive\Desktop\profrio\reportes\powerbi_dataset_completo.csv`
4. En **Origen del archivo**, asegúrate de que diga **65001: Unicode (UTF-8)** y haz clic en **Cargar**.

> Cada vez que corras `scripts\reporte-mensual.ps1` (o cada día 1 automáticamente), solo haz clic en **Actualizar** en Power BI Desktop y todos tus gráficos se pondrán al día.

## 2. Medidas DAX recomendadas
Crea estas medidas rápidas en Power BI (**Inicio → Nueva medida**):

```dax
Total Formularios = COUNTROWS(powerbi_dataset_completo)

Formularios Pendientes =
CALCULATE(COUNTROWS(powerbi_dataset_completo), powerbi_dataset_completo[estado] = "pendiente")

Formularios Facturados =
CALCULATE(COUNTROWS(powerbi_dataset_completo), powerbi_dataset_completo[estado] = "facturado")

% Facturado =
DIVIDE([Formularios Facturados], [Total Formularios], 0)

Monto Materiales = SUM(powerbi_dataset_completo[monto_total])
```

## 3. Gráficos sugeridos para tu Dashboard
- **Tarjetas (KPIs):** `Total Formularios`, `Formularios Pendientes`, `Formularios Facturados`, `Monto Materiales`
- **Barras horizontales:** Eje `tecnico` | Valores `Total Formularios` | Leyenda `tipo`
- **Columnas agrupadas por hora:** Eje `hora_numero` (0–23) o `franja_horaria` | Valores `Total Formularios` (muestra a qué hora trabajan más)
- **Línea de tiempo mensual:** Eje `periodo_mes` | Valores `Total Formularios`
- **Segmentadores (Filtros):** `periodo_mes`, `tecnico`, `tipo`, `estado`
