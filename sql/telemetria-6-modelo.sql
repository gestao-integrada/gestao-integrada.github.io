-- Telemetria 6: modelo do rastreador (APLICADO 30/12/2026, migration telemetria_6_modelo)
alter table tlt_devices add column if not exists modelo text;
update tlt_devices set modelo='FMC003' where imei='863719069372259' and modelo is null;
-- tlt_dispositivos devolve modelo: o gravado; senão detecta (manda IO de OBD 30/31/32/36/40/759 = FMC003, senão FMC150) e modelo_fixo
-- tlt_modelo(p_token, p_imei, p_modelo): grava o modelo (precisa permissão de edição)
