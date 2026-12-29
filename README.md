# VENTRO · ERP AUREA / VENTERO ESTUDIO

## Estructura
- `index.html`: la aplicación (editor, proyectos, almacén, planimetría). GitHub Pages la publica en la raíz.
- `aprobar.html`: página del cliente para aprobar un paquete con enlace y código. Debe tener pegada la clave **anon** en `const ANON`.
- `supabase/functions/make-server-e26c21fb/`: función de Supabase (`index.ts` + `aprobacion.ts`). Se despliegan **juntos**.
- `supabase/migrations/`: SQL en orden numérico. Cada uno se ejecuta una sola vez en el SQL Editor, después de una copia de seguridad.

## Puesta en marcha
1. Crea el repositorio (público o privado con GitHub Pages habilitado) y sube todo el contenido.
2. En GitHub: Settings → Pages → Source: rama `main`, carpeta `/ (root)`.
3. En `aprobar.html`, reemplaza `PEGAR_AQUI_LA_CLAVE_ANON` por la clave **anon legacy** de Supabase (API Keys → View legacy API keys).
4. En Supabase, ejecuta las migraciones 0001 a 0005 en orden. Si alguna ya se ejecutó, no la repitas.
5. Despliega la función `make-server-e26c21fb` con `index.ts` y `aprobacion.ts` juntos.

## Notas
- La clave `service_role` nunca va en el repositorio ni en el HTML. Solo existe como secreto de la función.
- La clave anon sí puede estar en `index.html` y `aprobar.html`: está diseñada para ser pública y la seguridad depende de las políticas RLS.
