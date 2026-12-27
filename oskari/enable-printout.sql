-- The printout bundle is already in the frontend build and registered in
-- oskari_bundle. The World views were created without it, so the toolbar
-- has no print button. Add it to every appsetup that already has a toolbar.

DO $$
DECLARE
    print_id integer;
BEGIN
    IF to_regclass('public.oskari_appsetup') IS NULL
       OR to_regclass('public.oskari_appsetup_bundles') IS NULL
       OR to_regclass('public.oskari_bundle') IS NULL THEN
        RETURN;
    END IF;

    SELECT id INTO print_id FROM oskari_bundle WHERE name = 'printout';
    IF print_id IS NULL THEN
        RETURN;
    END IF;

    INSERT INTO oskari_appsetup_bundles (
        appsetup_id, bundle_id, seqno, config, state, bundleinstance
    )
    SELECT
        a.id,
        print_id,
        COALESCE((
            SELECT max(ab.seqno) + 1
            FROM oskari_appsetup_bundles ab
            WHERE ab.appsetup_id = a.id
        ), 1),
        '{}',
        '{}',
        'printout'
    FROM oskari_appsetup a
    WHERE EXISTS (
        SELECT 1
        FROM oskari_appsetup_bundles ab
        JOIN oskari_bundle b ON b.id = ab.bundle_id
        WHERE ab.appsetup_id = a.id
          AND b.name = 'toolbar'
    )
    AND NOT EXISTS (
        SELECT 1
        FROM oskari_appsetup_bundles ab
        WHERE ab.appsetup_id = a.id
          AND ab.bundle_id = print_id
    );
END $$;
