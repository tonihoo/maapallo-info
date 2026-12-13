-- Admin imports stay in myfeatures until they are catalogue layers.
-- A catalogue row lets Tasojen oikeudet grant Guest view like any other layer.
-- Guest view also marks the import published, which is what the feature
-- service checks when someone other than the owner asks for the data.

CREATE OR REPLACE FUNCTION mp_register_admin_myfeatures() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    is_admin boolean;
    techname text;
    layer_id integer;
    res_id integer;
    admin_role text;
    group_id integer;
BEGIN
    SELECT EXISTS (
        SELECT 1
        FROM oskari_users u
        JOIN oskari_users_roles ur ON ur.user_id = u.id
        JOIN oskari_roles r ON r.id = ur.role_id
        WHERE u.uuid = NEW.owner_uuid AND r.name = 'Admin'
    ) INTO is_admin;

    IF NOT is_admin THEN
        RETURN NEW;
    END IF;

    techname := 'myf_' || NEW.id::text;
    -- The editor can rename the technical name, so match the import id first.
    -- A name-only lookup would insert a second catalogue row.
    SELECT id INTO layer_id
    FROM oskari_maplayer
    WHERE attributes ~ ('"myfeaturesId"[[:space:]]*:[[:space:]]*"' || NEW.id::text || '"')
    ORDER BY id
    LIMIT 1;
    IF layer_id IS NULL THEN
        SELECT id INTO layer_id FROM oskari_maplayer WHERE name = techname;
    END IF;

    IF layer_id IS NULL THEN
        INSERT INTO oskari_maplayer (
            type, name, url, locale, opacity, srs_name, version,
            internal, parentid, options, attributes
        ) VALUES (
            'wfslayer',
            techname,
            '',
            COALESCE(NEW.locale::text, '{}'),
            COALESCE(NEW.opacity, 100),
            'EPSG:3857',
            '1.1.0',
            false,
            -1,
            '{}',
            json_build_object('myfeaturesId', NEW.id::text)::text
        ) RETURNING id INTO layer_id;

        INSERT INTO oskari_resource (resource_type, resource_mapping)
        VALUES ('maplayer', layer_id::text)
        RETURNING id INTO res_id;

        SELECT id::text INTO admin_role FROM oskari_roles WHERE name = 'Admin';
        INSERT INTO oskari_resource_permission (resource_id, external_type, permission, external_id)
        SELECT res_id, 'ROLE', perm, admin_role
        FROM (VALUES ('VIEW_LAYER'), ('VIEW_PUBLISHED'), ('PUBLISH')) AS p(perm);

        SELECT id INTO group_id
        FROM oskari_maplayer_group
        WHERE locale LIKE '%"Julkaistut aineistot"%'
        ORDER BY id LIMIT 1;
        IF group_id IS NULL THEN
            INSERT INTO oskari_maplayer_group (locale, parentid, selectable, order_number)
            VALUES (
                '{"fi":{"name":"Julkaistut aineistot"},"sv":{"name":"Publicerade datamängder"},"en":{"name":"Published datasets"}}',
                -1, true, 1500000
            ) RETURNING id INTO group_id;
        END IF;
        INSERT INTO oskari_maplayer_group_link (maplayerid, groupid, order_number)
        SELECT layer_id, group_id, 1000000
        WHERE NOT EXISTS (
            SELECT 1 FROM oskari_maplayer_group_link
            WHERE maplayerid = layer_id AND groupid = group_id
        );
    ELSE
        UPDATE oskari_maplayer
        SET locale = COALESCE(NEW.locale::text, locale),
            opacity = COALESCE(NEW.opacity, opacity),
            attributes = json_build_object('myfeaturesId', NEW.id::text)::text
        WHERE id = layer_id;
    END IF;

    RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION mp_remove_admin_myfeatures() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    techname text;
    layer_id integer;
BEGIN
    techname := 'myf_' || OLD.id::text;
    SELECT id INTO layer_id FROM oskari_maplayer WHERE name = techname;
    IF layer_id IS NULL THEN
        RETURN OLD;
    END IF;
    DELETE FROM oskari_resource
    WHERE resource_type = 'maplayer' AND resource_mapping = layer_id::text;
    DELETE FROM oskari_maplayer WHERE id = layer_id;
    RETURN OLD;
END $$;

CREATE OR REPLACE FUNCTION mp_sync_myfeatures_published() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    rid bigint;
    mapping text;
    techname text;
    attrs text;
    feature_id text;
    guest_role text;
    visible boolean;
BEGIN
    rid := COALESCE(NEW.resource_id, OLD.resource_id);
    SELECT resource_mapping INTO mapping
    FROM oskari_resource
    WHERE id = rid AND resource_type = 'maplayer';
    IF mapping IS NULL THEN
        RETURN NULL;
    END IF;

    SELECT name, attributes INTO techname, attrs
    FROM oskari_maplayer WHERE id::text = mapping;
    -- The editor can rename the technical name, so the uuid in attributes
    -- is the import id. A myf_<uuid> name is only a fallback.
    feature_id := NULL;
    IF attrs IS NOT NULL THEN
        feature_id := substring(attrs FROM '"myfeaturesId"[[:space:]]*:[[:space:]]*"([^"]+)"');
    END IF;
    IF feature_id IS NULL AND techname LIKE 'myf_%' THEN
        feature_id := substr(techname, 5);
    END IF;
    IF feature_id IS NULL OR feature_id !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
        RETURN NULL;
    END IF;

    SELECT id::text INTO guest_role FROM oskari_roles WHERE name = 'Guest';
    -- Any catalogue copy of this import can grant Guest view. A renamed
    -- technical name must not be unpublished by a second row.
    SELECT EXISTS (
        SELECT 1
        FROM oskari_maplayer ml
        JOIN oskari_resource r ON r.resource_type = 'maplayer' AND r.resource_mapping = ml.id::text
        JOIN oskari_resource_permission p ON p.resource_id = r.id
        WHERE ml.attributes ~ ('"myfeaturesId"[[:space:]]*:[[:space:]]*"' || feature_id || '"')
          AND p.external_type = 'ROLE'
          AND p.external_id = guest_role
          AND p.permission = 'VIEW_LAYER'
    ) INTO visible;

    UPDATE myfeatures_layer SET published = visible WHERE id = feature_id::uuid;
    RETURN NULL;
EXCEPTION WHEN OTHERS THEN
    -- A failure here used to roll back the whole layer save.
    RAISE WARNING 'mp_sync_myfeatures_published skipped: %', SQLERRM;
    RETURN NULL;
END $$;

DROP TRIGGER IF EXISTS mp_register_admin_myfeatures ON myfeatures_layer;
CREATE TRIGGER mp_register_admin_myfeatures
    AFTER INSERT OR UPDATE OF locale, opacity, owner_uuid
    ON myfeatures_layer
    FOR EACH ROW
    EXECUTE PROCEDURE mp_register_admin_myfeatures();

DROP TRIGGER IF EXISTS mp_remove_admin_myfeatures ON myfeatures_layer;
CREATE TRIGGER mp_remove_admin_myfeatures
    AFTER DELETE ON myfeatures_layer
    FOR EACH ROW
    EXECUTE PROCEDURE mp_remove_admin_myfeatures();

DROP TRIGGER IF EXISTS mp_sync_myfeatures_published ON oskari_resource_permission;
CREATE TRIGGER mp_sync_myfeatures_published
    AFTER INSERT OR DELETE ON oskari_resource_permission
    FOR EACH ROW
    EXECUTE PROCEDURE mp_sync_myfeatures_published();

-- The map loads an imported layer through DescribeLayer, which returns
-- myfeatures options.styles.default and ignores the catalogue style row.
-- Copy the selected catalogue style there so property colors are drawn.
CREATE OR REPLACE FUNCTION mp_sync_myfeatures_style() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    map_id integer;
    attrs text;
    selected text;
    feature_id text;
    style_json text;
    parsed jsonb;
    nested jsonb;
BEGIN
    IF TG_TABLE_NAME = 'oskari_maplayer_style' THEN
        map_id := NEW.layer_id;
    ELSE
        map_id := NEW.id;
    END IF;

    SELECT attributes, style INTO attrs, selected
    FROM oskari_maplayer WHERE id = map_id;
    feature_id := NULL;
    IF attrs IS NOT NULL THEN
        feature_id := substring(attrs FROM '"myfeaturesId"[[:space:]]*:[[:space:]]*"([^"]+)"');
    END IF;
    IF feature_id IS NULL OR feature_id !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
        IF TG_TABLE_NAME = 'oskari_maplayer_style' THEN
            RETURN NEW;
        END IF;
        RETURN NULL;
    END IF;

    SELECT s.style INTO style_json
    FROM oskari_maplayer_style s
    WHERE s.layer_id = map_id
      AND (selected IS NULL OR s.id::text = selected)
    ORDER BY CASE WHEN s.id::text = selected THEN 0 ELSE 1 END, s.id DESC
    LIMIT 1;
    IF style_json IS NULL THEN
        IF TG_TABLE_NAME = 'oskari_maplayer_style' THEN
            RETURN NEW;
        END IF;
        RETURN NULL;
    END IF;

    -- Pasting the whole document into the featureStyle box stores
    -- {featureStyle: {featureStyle, optionalStyles}}. DescribeLayer reads
    -- only the outer featureStyle, so lift the inner document out.
    BEGIN
        parsed := style_json::jsonb;
        nested := parsed -> 'featureStyle';
        IF jsonb_typeof(nested) = 'object' AND (nested ? 'featureStyle') THEN
            parsed := jsonb_build_object(
                'featureStyle', nested -> 'featureStyle',
                'optionalStyles', CASE
                    WHEN jsonb_typeof(parsed -> 'optionalStyles') = 'array'
                         AND jsonb_array_length(parsed -> 'optionalStyles') > 0
                        THEN parsed -> 'optionalStyles'
                    WHEN jsonb_typeof(nested -> 'optionalStyles') = 'array'
                        THEN nested -> 'optionalStyles'
                    ELSE '[]'::jsonb
                END
            );
            style_json := parsed::text;
        END IF;
    EXCEPTION WHEN OTHERS THEN
        NULL;
    END;

    UPDATE myfeatures_layer
    SET options = jsonb_set(
        COALESCE(options::jsonb, '{}'::jsonb),
        '{styles,default}',
        style_json::jsonb,
        true
    )::json
    WHERE id = feature_id::uuid;

    IF TG_TABLE_NAME = 'oskari_maplayer_style' THEN
        RETURN NEW;
    END IF;
    RETURN NULL;
EXCEPTION WHEN OTHERS THEN
    IF TG_TABLE_NAME = 'oskari_maplayer_style' THEN
        RETURN NEW;
    END IF;
    RETURN NULL;
END $$;

DROP TRIGGER IF EXISTS mp_sync_myfeatures_style ON oskari_maplayer_style;
CREATE TRIGGER mp_sync_myfeatures_style
    AFTER INSERT OR UPDATE OF style
    ON oskari_maplayer_style
    FOR EACH ROW
    EXECUTE PROCEDURE mp_sync_myfeatures_style();

DROP TRIGGER IF EXISTS mp_sync_myfeatures_selected_style ON oskari_maplayer;
CREATE TRIGGER mp_sync_myfeatures_selected_style
    AFTER UPDATE OF style
    ON oskari_maplayer
    FOR EACH ROW
    EXECUTE PROCEDURE mp_sync_myfeatures_style();

-- Imports made before the trigger existed.
UPDATE myfeatures_layer
SET opacity = opacity
WHERE owner_uuid IN (
    SELECT u.uuid
    FROM oskari_users u
    JOIN oskari_users_roles ur ON ur.user_id = u.id
    JOIN oskari_roles r ON r.id = ur.role_id
    WHERE r.name = 'Admin'
);

-- Guest view on any catalogue copy of an import makes the features readable.
UPDATE myfeatures_layer mf
SET published = EXISTS (
    SELECT 1
    FROM oskari_maplayer ml
    JOIN oskari_resource r ON r.resource_type = 'maplayer' AND r.resource_mapping = ml.id::text
    JOIN oskari_resource_permission p ON p.resource_id = r.id
    JOIN oskari_roles role ON role.id::text = p.external_id AND role.name = 'Guest'
    WHERE ml.attributes ~ ('"myfeaturesId"[[:space:]]*:[[:space:]]*"' || mf.id::text || '"')
      AND p.external_type = 'ROLE'
      AND p.permission = 'VIEW_LAYER'
);
