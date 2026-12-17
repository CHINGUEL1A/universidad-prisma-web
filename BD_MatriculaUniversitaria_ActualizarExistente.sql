-- Actualizacion aditiva para una BD ya creada con el script original.
-- No vuelve a crear la base, las tablas ni los datos existentes.
-- Complemento: cupos, prerrequisitos, limite de creditos, historial y pagos mensuales.
USE [BD_MatriculaUniversitaria]
GO

IF COL_LENGTH(N'dbo.tb_curso', N'capacidad_maxima') IS NULL
    ALTER TABLE dbo.tb_curso ADD capacidad_maxima INT NOT NULL
        CONSTRAINT DF_tb_curso_capacidad DEFAULT (40) WITH VALUES;
GO
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name=N'CK_tb_curso_capacidad')
    ALTER TABLE dbo.tb_curso WITH CHECK ADD CONSTRAINT CK_tb_curso_capacidad CHECK (capacidad_maxima > 0);
GO
IF COL_LENGTH(N'dbo.tb_pago', N'mes_correspondiente') IS NULL
    ALTER TABLE dbo.tb_pago ADD mes_correspondiente DATE NULL;
IF COL_LENGTH(N'dbo.tb_pago', N'medio_pago') IS NULL
    ALTER TABLE dbo.tb_pago ADD medio_pago NVARCHAR(30) NULL;
IF COL_LENGTH(N'dbo.tb_pago', N'referencia_operacion') IS NULL
    ALTER TABLE dbo.tb_pago ADD referencia_operacion NVARCHAR(100) NULL;
IF COL_LENGTH(N'dbo.tb_pago', N'fecha_vencimiento') IS NULL
    ALTER TABLE dbo.tb_pago ADD fecha_vencimiento DATE NULL;
GO
ALTER TABLE dbo.tb_pago ALTER COLUMN fecha_pago DATE NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.tb_pago') AND name=N'UX_tb_pago_matricula_mes')
    CREATE UNIQUE INDEX UX_tb_pago_matricula_mes ON dbo.tb_pago(id_matricula,mes_correspondiente)
    WHERE mes_correspondiente IS NOT NULL;
GO
CREATE OR ALTER PROCEDURE dbo.sp_agregar_curso_matricula
    @id_matricula INT,
    @id_curso INT,
    @id_docente INT = NULL,
    @turno CHAR(1) = NULL,
    @dia_semana NVARCHAR(12) = NULL,
    @hora_inicio TIME(0) = NULL,
    @hora_fin TIME(0) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRAN;
        DECLARE @periodo VARCHAR(10), @dni CHAR(8), @estado VARCHAR(20),
                @carrera INT, @ciclo INT, @prerequisito NVARCHAR(300),
                @creditos INT, @capacidad INT, @ocupados INT, @creditosActuales INT;

        SELECT @periodo=m.id_periodo, @dni=m.dni_alumno, @estado=m.estado
        FROM dbo.tb_matricula AS m WITH (UPDLOCK, HOLDLOCK)
        WHERE m.id_matricula=@id_matricula;
        IF @periodo IS NULL THROW 51001, N'No existe la matrícula indicada.', 1;
        IF @estado NOT IN ('Pendiente','Confirmada') THROW 51002, N'La matrícula no admite cursos.', 1;

        SELECT @carrera=c.id_carrera, @ciclo=ci.numero_ciclo,
               @prerequisito=c.prerequisito, @creditos=c.creditos,
               @capacidad=c.capacidad_maxima
        FROM dbo.tb_curso AS c WITH (UPDLOCK, HOLDLOCK)
        INNER JOIN dbo.tb_ciclo AS ci ON ci.id_ciclo=c.id_ciclo
        WHERE c.id_curso=@id_curso;
        IF @carrera IS NULL THROW 51003, N'No existe el curso indicado.', 1;

        SELECT @ocupados=COUNT(*)
        FROM dbo.tb_detalle_matricula AS d
        INNER JOIN dbo.tb_matricula AS m ON m.id_matricula=d.id_matricula
        WHERE d.id_curso=@id_curso AND m.id_periodo=@periodo
          AND m.estado IN ('Pendiente','Confirmada');
        IF @ocupados >= @capacidad THROW 51004, N'El curso alcanzó su cupo.', 1;

        SELECT @creditosActuales=COALESCE(SUM(c.creditos),0)
        FROM dbo.tb_detalle_matricula AS d
        INNER JOIN dbo.tb_curso AS c ON c.id_curso=d.id_curso
        WHERE d.id_matricula=@id_matricula;
        IF @creditosActuales + @creditos > 21 THROW 51005, N'El máximo es 21 créditos por matrícula.', 1;

        IF NULLIF(LTRIM(RTRIM(@prerequisito)),N'') IS NOT NULL
           AND @prerequisito NOT IN (N'Ninguno',N'Ninguna')
           AND EXISTS (
               SELECT 1
               FROM STRING_SPLIT(REPLACE(@prerequisito,N'/',N';'),N';') AS r
               WHERE LTRIM(RTRIM(r.value)) NOT IN (N'',N'Ninguno',N'Ninguna')
                 AND NOT EXISTS (
                     SELECT 1
                     FROM dbo.tb_curso AS prev
                     INNER JOIN dbo.tb_ciclo AS prevCiclo ON prevCiclo.id_ciclo=prev.id_ciclo
                     INNER JOIN dbo.tb_detalle_matricula AS nota ON nota.id_curso=prev.id_curso AND nota.nota>=12
                     INNER JOIN dbo.tb_matricula AS matPrev ON matPrev.id_matricula=nota.id_matricula
                     WHERE prev.id_carrera=@carrera
                       AND prev.nombre_curso=LTRIM(RTRIM(r.value))
                       AND prevCiclo.numero_ciclo<@ciclo
                       AND matPrev.dni_alumno=@dni
                       AND matPrev.estado='Confirmada'
                 )
           ) THROW 51006, N'Falta aprobar uno o más prerrequisitos con nota mínima 12.', 1;

        IF @dia_semana IS NOT NULL AND @hora_inicio IS NOT NULL AND @hora_fin IS NOT NULL
           AND EXISTS (
               SELECT 1 FROM dbo.tb_detalle_matricula AS d
               WHERE d.id_matricula=@id_matricula AND d.dia_semana=@dia_semana
                 AND d.hora_inicio<@hora_fin AND @hora_inicio<d.hora_fin
           ) THROW 51007, N'El horario se cruza con otro curso de la matrícula.', 1;

        INSERT INTO dbo.tb_detalle_matricula
            (id_matricula,id_curso,id_docente,turno,dia_semana,hora_inicio,hora_fin)
        VALUES (@id_matricula,@id_curso,@id_docente,@turno,@dia_semana,@hora_inicio,@hora_fin);
        COMMIT;
        SELECT SCOPE_IDENTITY() AS id_detalle_creado,
               @capacidad-@ocupados-1 AS vacantes_restantes,
               @creditosActuales+@creditos AS creditos_matriculados;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_registrar_pago_mensual
    @id_matricula INT,
    @mes_correspondiente DATE,
    @monto DECIMAL(8,2),
    @medio_pago NVARCHAR(30)=N'Yape',
    @referencia_operacion NVARCHAR(100)=NULL,
    @fecha_vencimiento DATE=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @mes_correspondiente IS NULL OR DAY(@mes_correspondiente)<>1
        THROW 51011, N'El mes debe enviarse usando el día 1 de ese mes.', 1;
    IF @monto<=0 THROW 51012, N'El monto debe ser mayor que cero.', 1;
    IF @medio_pago NOT IN (N'Yape',N'Transferencia',N'Efectivo',N'Otro')
        THROW 51013, N'Medio de pago no permitido.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.tb_matricula WHERE id_matricula=@id_matricula)
        THROW 51014, N'No existe la matrícula indicada.', 1;
    INSERT INTO dbo.tb_pago
        (id_matricula,monto,fecha_pago,estado_pago,mes_correspondiente,medio_pago,referencia_operacion,fecha_vencimiento)
    VALUES
        (@id_matricula,@monto,NULL,'Pendiente',@mes_correspondiente,@medio_pago,@referencia_operacion,@fecha_vencimiento);
    SELECT SCOPE_IDENTITY() AS id_pago_creado;
END;
GO
CREATE OR ALTER VIEW dbo.vw_historial_cursos_alumno
AS
SELECT a.dni_alumno,a.nombres_completos,ca.nombre_carrera,p.id_periodo,
       ci.numero_ciclo,c.nombre_curso,c.creditos,d.nota,
       CASE WHEN d.nota IS NULL THEN N'Pendiente'
            WHEN d.nota>=12 THEN N'Aprobado'
            ELSE N'Desaprobado - repetir' END AS resultado
FROM dbo.tb_detalle_matricula AS d
INNER JOIN dbo.tb_matricula AS m ON m.id_matricula=d.id_matricula
INNER JOIN dbo.tb_alumno AS a ON a.dni_alumno=m.dni_alumno
INNER JOIN dbo.tb_carrera AS ca ON ca.id_carrera=a.id_carrera
INNER JOIN dbo.tb_curso AS c ON c.id_curso=d.id_curso
INNER JOIN dbo.tb_ciclo AS ci ON ci.id_ciclo=c.id_ciclo
INNER JOIN dbo.tb_periodo AS p ON p.id_periodo=m.id_periodo;
GO
-- Avance academico: requiere nota aprobatoria en cada curso del ciclo actual.
CREATE OR ALTER PROCEDURE dbo.sp_avanzar_ciclo_alumno
    @dni CHAR(8)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ciclo INT, @id_carrera INT;
    SELECT @ciclo=a.ciclo_actual,@id_carrera=a.id_carrera
    FROM dbo.tb_alumno AS a WHERE a.dni_alumno=@dni AND a.activo=1;
    IF @ciclo IS NULL THROW 51021, N'No existe el alumno activo.', 1;
    IF @ciclo>=10
    BEGIN
        SELECT @ciclo AS ciclo_actual,CAST(0 AS bit) AS avanzo;
        RETURN;
    END;
    IF NOT EXISTS (
        SELECT 1 FROM dbo.tb_curso AS c
        INNER JOIN dbo.tb_ciclo AS ci ON ci.id_ciclo=c.id_ciclo
        WHERE c.id_carrera=@id_carrera AND ci.numero_ciclo=@ciclo
    ) THROW 51022, N'No hay cursos configurados para el ciclo actual.', 1;
    IF EXISTS (
        SELECT 1 FROM dbo.tb_curso AS c
        INNER JOIN dbo.tb_ciclo AS ci ON ci.id_ciclo=c.id_ciclo
        WHERE c.id_carrera=@id_carrera AND ci.numero_ciclo=@ciclo
          AND NOT EXISTS (
              SELECT 1 FROM dbo.tb_detalle_matricula AS d
              INNER JOIN dbo.tb_matricula AS m ON m.id_matricula=d.id_matricula
              WHERE d.id_curso=c.id_curso AND d.nota>=12
                AND m.dni_alumno=@dni AND m.estado='Confirmada'
          )
    )
    BEGIN
        SELECT @ciclo AS ciclo_actual,CAST(0 AS bit) AS avanzo;
        RETURN;
    END;
    UPDATE dbo.tb_alumno SET ciclo_actual=@ciclo+1 WHERE dni_alumno=@dni;
    INSERT INTO dbo.tb_auditoria(accion,detalle)
    VALUES(N'Avance de ciclo',CONCAT(N'DNI: ',@dni,N'; ciclo: ',@ciclo,N' -> ',@ciclo+1));
    SELECT @ciclo+1 AS ciclo_actual,CAST(1 AS bit) AS avanzo;
END;
GO
CREATE OR ALTER PROCEDURE dbo.sp_actualizar_nota_curso
    @id_detalle INT,
    @nueva_nota DECIMAL(4,2)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @nueva_nota NOT BETWEEN 0 AND 20 THROW 50021, N'La nota debe estar entre 0 y 20.', 1;
    DECLARE @dni CHAR(8);
    SELECT @dni=m.dni_alumno
    FROM dbo.tb_detalle_matricula AS d
    INNER JOIN dbo.tb_matricula AS m ON m.id_matricula=d.id_matricula
    WHERE d.id_detalle=@id_detalle;
    IF @dni IS NULL THROW 50022, N'No existe el detalle de matrícula.', 1;
    UPDATE dbo.tb_detalle_matricula SET nota=@nueva_nota WHERE id_detalle=@id_detalle;
    INSERT INTO dbo.tb_auditoria(accion,detalle)
    VALUES(N'Actualización de nota',CONCAT(N'Detalle: ',@id_detalle,N'; nueva nota: ',@nueva_nota));
    EXEC dbo.sp_avanzar_ciclo_alumno @dni=@dni;
END;
GO