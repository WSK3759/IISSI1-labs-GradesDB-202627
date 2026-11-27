USE grados;

-- DISPARADORES (Triggers)

-- Sintaxis básica:

/*

DELIMITER //
CREATE OR REPLACE TRIGGER nombre_trigger
{BEFORE | AFTER} {INSERT | UPDATE | DELETE | INSERT OR UPDATE} ON nombre_tabla
FOR EACH ROW
BEGIN
    -- Código del trigger
    -- Puede usar NEW.columna (valor nuevo)
    -- Puede usar OLD.columna (valor antiguo en UPDATE/DELETE)
END //
DELIMITER ;

*/

-- TRIGGER RN08: Edad mínima para selectividad
DELIMITER //
CREATE OR REPLACE TRIGGER t_biu_students_rn08
BEFORE INSERT OR UPDATE ON students
FOR EACH ROW
BEGIN
	DECLARE v_age TINYINT;
	IF NEW.access_method = 'Selectividad' THEN
		-- La edad esta en people: el id del alumno es el de la persona (herencia)
		SELECT age INTO v_age FROM people WHERE person_id = NEW.student_id;
		IF v_age < 16 THEN
			SIGNAL SQLSTATE '45000'
				SET MESSAGE_TEXT = 'RN08: No se puede acceder por Selectividad con menos de 16 años';
		END IF;
	END IF;
	
END //
DELIMITER ;

-- TRIGGER RN02: Nota solo en grupos donde este matriculado
-- RN02: un alumno solo puede tener notas en grupos a los que pertenece
DELIMITER //
CREATE OR REPLACE TRIGGER t_biu_grades_rn02
BEFORE INSERT OR UPDATE ON grades
FOR EACH ROW
BEGIN 
	DECLARE v_count INT;
	-- ¿Está el alumno en el grupo de la nota?
	SELECT COUNT(*) INTO v_count
	FROM group_enrollments ge 
	WHERE ge.student_id = NEW.student_id
		AND ge.group_id = NEW.group_id;

	IF v_count = 0 THEN
		SIGNAL SQLSTATE '45000'
			SET MESSAGE_TEXT = 'RN02: El alumno no pertenece al grupo indicado';
	END IF;
END //
DELIMITER ;

-- trigger RN17: una nota por asignatura, convocatoria y año
-- RN17: un alumno no puede tener más de una nota para la misma asignatura,
-- convocatoria y año académico (aunque sean de grupos distintos)
DELIMITER //
CREATE OR REPLACE TRIGGER t_biu_grades_rn17
BEFORE INSERT OR UPDATE ON grades
FOR EACH ROW
BEGIN
	DECLARE v_exists INT;
	DECLARE v_subject_id INT;
	DECLARE v_academic_year YEAR;
	
	-- calcular la asignatura y año academico para el grupo de la nota
	SELECT subject_id, academic_year INTO v_subject_id, v_academic_year
	FROM groups g 
	WHERE g.group_id = NEW.group_id;
	
	-- otras notas del alumno en esa asignatura, convocatoria y año, en cualquier grupo
	SELECT COUNT(*) INTO v_exists
	FROM grades g
	JOIN groups gr ON gr.group_id = g.group_id
	WHERE g.student_id = NEW.student_id
		AND g.exam_call = NEW.exam_call
		AND gr.subject_id = v_subject_id
		AND gr.academic_year = v_academic_year
		-- excluye la propia fila al actualizar (en INSERT, NEW.grade_id vale 0)
		AND g.grade_id <> NEW.grade_id;
	
	IF v_exists > 0 THEN
	 SIGNAL SQLSTATE '45000'
	 	SET MESSAGE_TEXT = 'RN17: Ya existe una nota para la misma asignatura, convocatoria y año academico';
	END IF;

END //
DELIMITER ;

-- TRIGGER RN05: Límite de cambio en notas
-- RN05: una nota no puede modificarse en más de 4 puntos solo en UPDATE (al insertar no hay valor anterior)
DELIMITER //
CREATE OR REPLACE TRIGGER t_bu_grades_rn05
BEFORE UPDATE ON grades -- SOLO EN UPDATE
FOR EACH ROW
BEGIN
	DECLARE new_grade INT;
	DECLARE old_grade INT;
	
	-- guardar la nota nueva insertada o actualizada
	SELECT g.grade_value INTO new_grade
	FROM grades g
	WHERE g.grade_id = NEW.grade_id;
	
	-- guardar la antigua nota 
	SELECT g.grade_value INTO old_grade
	FROM grades g
	WHERE g.grade_id = OLD.grade_id;
	
	-- comprobar que la variación (en UPDATE) es <= 4
	IF ABS(new_grade - old_grade) > 4 THEN 
		SIGNAL SQLSTATE '45000'
			SET MESSAGE_TEXT = 'RN05: una nota no puede modificarse en más de 4 puntos';
	END IF;		
END //
DELIMITER ;

-- TRIGGER RN03: Máximo de profesores por grupo
-- RN03: un grupo no puede tener más de 2 profesores asignados
DELIMITER //
CREATE OR REPLACE TRIGGER t_biu_teaching_loads_rn03
BEFORE INSERT OR UPDATE ON teaching_loads
FOR EACH ROW
BEGIN
	DECLARE v_count_pf INT;
	
	-- Se comprueba solo si la asignación entra en un grupo:
    -- - en INSERT, OLD.group_id vale NULL: entra siempre
	-- - EN UPDATE: entra si cambia de grupo (<=> trata NULL como un valor)
	IF NOT (NEW.group_id <=> OLD.group_id) THEN
		SELECT COUNT(*) INTO v_count_pf
		FROM teaching_loads
		WHERE group_id = NEW.group_id;
		
		-- comprobar que no hay mas de 2 profesores por grupo
		IF v_count_pf > 2 THEN
			SIGNAL SQLSTATE '45000'
				SET MESSAGE_TEXT = 'RN03: un grupo no puede tener más de 2 profesores asignados';
		END IF;
	END IF;
END //
DELIMITER ;

-- Triggers RN04 y RN07: Límites de grupos por estudiante
-- RN04: un alumno solo puede estar en un grupo de teoría y en uno de
-- laboratorio por asignatura
-- RN07: el alumno debe estar matriculado en la asignatura del grupo.
DELIMITER //
CREATE OR REPLACE TRIGGER t_biu_students_groups_rn04_rn07
BEFORE INSERT OR UPDATE ON group_enrollments
FOR EACH ROW
BEGIN 
	DECLARE v_subject_id INT;
	DECLARE v_activity VARCHAR(15);
	DECLARE v_old_subject_id INT;
	DECLARE v_old_activity VARCHAR(15);
	
	-- 1. asignatura y actividad del grupo nuevo
	SELECT g.subject_id, g.activity INTO v_subject_id, v_activity 
	FROM groups g 
	WHERE g.group_id = NEW.group_id;
	
	-- 2. asignatura y actividad del grupo anterior
	-- en INSERT, OLD.group_id vale NULL y quedan a NULL
	SET v_old_subject_id = (SELECT subject_id FROM groups WHERE group_id = OLD.group_id);
	SET v_old_activity = (SELECT activity FROM groups WHERE group_id = OLD.group_id);
	
	
	IF NOT f_is_student_enrolled (NEW.student_id, v_subject_id) THEN 
		SIGNAL SQLSTATE '45000'
			SET MESSAGE_TEXT = 'RN07: el alumno debe estar matriculado en la asignatura del grupo.';
	END IF;
	
	-- RN04 solo se comprueba si el alumno entra en un grupo de otra asignatura
	-- o actividad (cambiar de L1 a L2 de la misma asignatura está permitido)
	-- En INSERT, OLD y las variables v_old_* valen NULL: se comprueba siempre
	IF NOT (NEW.student_id <=> OLD.student_id
		AND v_subject_id <=> v_old_subject_id
		AND v_activity <=> V_old_activity)
		AND f_student_group_limit (NEW.student_id, v_subject_id, v_activity) THEN
			IF v_activity = 'Teoría' THEN
				SIGNAL SQLSTATE '45000'
					SET MESSAGE_TEXT = 'RN04: Solo puede haber un grupo de teoría por asignatura y alumno';
			ELSE
				SIGNAL SQLSTATE '45000'
					SET MESSAGE_TEXT = 'RN04: Solo puede haber un grupo de laboratorio por asignatura y alumno';
			END IF;
	END IF;
END //
DELIMITER ;

-- Trigger RN06: Límites de grupos por asignatura
-- RN06: por asignatura y año académico, como máximo un grupo de teoría y dos
-- de laboratorio
/*
DELIMITER //
CREATE OR REPLACE TRIGGER t_biu_groups_rn06
BEFORE INSERT OR UPDATE ON groups
FOR EACH ROW
BEGIN
	-- 1. Obtener el subject_id, academic_year nuevos insertados
	DECLARE v_subject_id INT;
	DECLARE v_academic_year YEAR;
	
	SELECT g.subject_id, g.academic_year INTO v_subject_id, v_academic_year
	FROM groups g
	WHERE g.group_id = NEW.group_id;
	
	-- 2. Comprobar con la funcion f_subject_group_limit_reached si se ha alcanzado el limite para cada tipo de actividad
	IF f_subject_group_limit_reached(v_subject_id, 'Teoría', v_academic_year) OR f_subject_group_limit_reached(v_subject_id, 'Laboratorio', v_academic_year) THEN
		SIGNAL SQLSTATE '45000'
			SET MESSAGE_TEXT = 'RN06: Solo puede haber 1 grupo de teoría y 2 de laboratorio por asignatura y año académico.';
	END IF;
END //
DELIMITER ;
*/
DELIMITER //
CREATE OR REPLACE TRIGGER t_biu_groups_rn06
BEFORE INSERT OR UPDATE ON groups
FOR EACH ROW
BEGIN
	-- Se comprueba si el grupo entra en otra asignatura, actividad o año:
	-- - en INSERT, OLD vale NULL: se comprueba siempre
	-- - en UPDATE, solo si cambia alguno de los tres (<=> trata NULL como un valor)
	IF NOT (NEW.subject_id <=> OLD.subject_id
			AND NEW.activity <=> OLD.activity
			AND NEW.academic_year <=> OLD.academic_year) THEN
			IF f_subject_group_limit_reached (NEW.subject_id, NEW.activity, NEW.academic_year) THEN
				IF NEW.activity = 'Teoría' THEN
					SIGNAL SQLSTATE '45000'
						SET MESSAGE_TEXT = 'RN06: Solo puede existir un grupo de teoria por asignatura y año academico';
				ELSE
					SIGNAL SQLSTATE '45000'
						SET MESSAGE_TEXT = 'RN06: Solo pueden existir dos grupos de laboratorio por asignatura y año academico';
				END IF;
			END IF;
	END IF;
END //
DELIMITER ;


-- EJERCICIOS PROPUESTOS
-- 3. Trigger: Validar que un grado no pueda tener más de 240 créditos 
-- en total sumando todas sus asignaturas

DELIMITER //
CREATE OR REPLACE TRIGGER t_biu_degrees_rn_max_credits
BEFORE INSERT OR UPDATE ON degrees
FOR EACH ROW
BEGIN
	DECLARE v_total_credits INT;
	-- 1. sumar los creditos de todas las asignaturas para el NUEVO grado
	-- - en INSERT, OLD vale NULL: se comprueba siempre
	-- - en UPDATE, solo si cambia alguno de los tres (<=> trata NULL como un valor)
	IF NOT (NEW.degree_id <=> OLD.degree_id AND NEW.degree_name <=> OLD.degree_name) THEN
		-- Calcular el numero de créditos para el nuevo grado
		SELECT SUM(s.credits) INTO v_total_credits
		FROM subjects s
		WHERE s.degree_id = NEW.degree_id;
		-- Verificar regla de negocio
		IF v_total_credits > 240 THEN
			SIGNAL SQLSTATE '45000'
				SET MESSAGE_TEXT = 'RN: Un grado no puede tener más de 240 créditos';
		END IF;
	END IF;
END //
DELIMITER ;

-- 4. Trigger: Validar que un estudiante no pueda estar matriculado en más de 60 créditos por año académico.

-- FUNCION AUXLIAR: f_total_credits_student -> dado un alumno y un año academico, cuenta cuántos créditos está matriculado en ese año académico
DELIMITER //
CREATE OR REPLACE FUNCTION f_student_total_credits_year (p_student_id INT, p_academic_year YEAR)
RETURNS INT
DETERMINISTIC
READS SQL DATA
BEGIN
	-- guardar el total de creditos
	DECLARE v_total INT;
	-- crear la consulta
	SELECT DISTINCT COALESCE(SUM(sub.credits), 0) INTO v_total
	FROM (
		SELECT DISTINCT s.subject_id, s.credits
		FROM subjects s
		JOIN groups g ON s.subject_id = g.subject_id 
		JOIN group_enrollments ge ON g.group_id = ge.group_id
		WHERE ge.student_id = p_student_id AND g.academic_year = p_academic_year
	) AS sub;
	
	RETURN v_total;
END //
DELIMITER ;


DELIMITER //
CREATE OR REPLACE TRIGGER t_biu_group_enrollments_rn_max_credits_per_student
BEFORE INSERT OR UPDATE ON group_enrollments
FOR EACH ROW
BEGIN
	DECLARE v_subject_id INT;
	DECLARE v_academic_year YEAR;
	DECLARE v_credits INT;
	DECLARE v_already_in_subject INT;
	DECLARE v_current_credits INT;
	DECLARE v_new_total INT;


	-- 1. obtener la asignatura, año academico, y creditos del nuevo grupo
	SELECT subject_id, academic_year, INTO v_subject_id, v_academic_year
	FROM groups
	WHERE group_id = NEW.group_id;

	SELECT credits INTO v_credits
	FROM subjects
	WHERE subject_id = v_subject_id;

	-- 2. Comprobar si el estudiante ya estaba en algun grupo de esta misma asignatura ese año
	-- (usando el operador <=> para ignorar la fila actual en caso de UPDATE)
	SELECT COUNT(*) INTO v_already_in_subject
	FROM group_enrollments ge 
	JOIN groups g ON g.group_id = ge.group_id 
	WHERE ge.student_id = NEW.student_id
		AND g.subject_id = v_subject_id 
		AND g.academic_year = v_academic_year
		AND NOT (ge.group_id <=> OLD.group_id);
	
	-- 3. Calcular los creditos actuales matriculados en el año
	SET v_current_credits = f_student_total_credits_year (NEW.student_id, v_academic_year)
	
	-- 4. Si la asignatura es nueva para el alumno en este año, sumamos sus creditos
	IF v_already_in_subject = 0 THEN
		SET v_new_total = v_current_credits + v_credits;
	ELSE
		SET v_new_total = v_current_credits;
	END IF;
	
	-- 5. Abortar si la matricula supera los 60 creditos
	IF new_total > 60 THEN
		SIGNAL SQLSTATE '45000'
			SET MESSAGE_TEXT = 'RN_CREDITS: El estudiante no puede estar matriculado en más de 60 créditos por año académico';
	END IF;
END //
DELIMITER ;










	
