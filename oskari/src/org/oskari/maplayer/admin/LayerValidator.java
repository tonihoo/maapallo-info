package org.oskari.maplayer.admin;

import fi.nls.oskari.domain.map.OskariLayer;
import fi.nls.oskari.log.LogFactory;
import fi.nls.oskari.log.Logger;
import fi.nls.oskari.service.ServiceRuntimeException;
import fi.nls.oskari.util.ConversionHelper;
import fi.nls.oskari.util.IOHelper;
import fi.nls.oskari.util.PropertyUtil;
import org.oskari.maplayer.model.MapLayer;
import org.oskari.util.HtmlHelper;

import java.lang.reflect.Method;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.stream.Collectors;

/**
 * Oskari 3.4 LayerValidator, with one change: admin-imported MyFeatures layers
 * are catalogue rows of type wfslayer and have no remote WFS address. Their
 * URL may be empty so styling can be saved. Other WFS layers still require one.
 */
public class LayerValidator {

    private static final Logger LOG = LogFactory.getLogger(LayerValidator.class);
    private static final Map<String, Set<String>> MANDATORY_FIELDS = new HashMap<>();
    private static final String IMPORTED_NAME_PREFIX = "myf_";

    static {
        MANDATORY_FIELDS.put(OskariLayer.TYPE_WMS, ConversionHelper.asSet("name", "url", "version"));
        MANDATORY_FIELDS.put(OskariLayer.TYPE_WFS, ConversionHelper.asSet("name", "url", "version"));
        MANDATORY_FIELDS.put(OskariLayer.TYPE_WMTS, ConversionHelper.asSet("name", "url"));
        MANDATORY_FIELDS.put(OskariLayer.TYPE_VECTOR_TILE, ConversionHelper.asSet("url"));
        MANDATORY_FIELDS.put(OskariLayer.TYPE_ARCGIS93, ConversionHelper.asSet("url"));
        MANDATORY_FIELDS.put(OskariLayer.TYPE_ARCGIS_CACHE, ConversionHelper.asSet("url"));
        MANDATORY_FIELDS.put(OskariLayer.TYPE_3DTILES, Collections.emptySet());
        MANDATORY_FIELDS.put(OskariLayer.TYPE_BINGLAYER, ConversionHelper.asSet("options.apiKey"));
    }

    private static final Set<String> RESERVED_PARAMS = ConversionHelper.asSet("service", "request", "version");

    public static Map<String, Map<String, String>> validateLocale(Map<String, Map<String, String>> locale) throws IllegalArgumentException {
        if (locale == null) {
            throw new IllegalArgumentException("Localization for layer names missing");
        }
        String lang = PropertyUtil.getDefaultLanguage();
        Map<String, String> langLocale = locale.getOrDefault(lang, Collections.emptyMap());
        if (langLocale.get("name") == null) {
            throw new IllegalArgumentException("Name missing for default language: " + lang);
        }
        return locale;
    }

    public static String sanitizeUrl(final String url) throws IllegalArgumentException {
        return sanitizeUrl(url, RESERVED_PARAMS);
    }

    public static String sanitizeUrl(final String url, Set<String> paramsToRemove) throws IllegalArgumentException {
        try {
            String baseURL = IOHelper.removeQueryString(url);
            Map<String, List<String>> params = IOHelper.parseQuerystring(url);
            if (paramsToRemove != null) {
                List<String> problematicParams = params.keySet()
                        .stream().filter(key -> paramsToRemove.contains(key.toLowerCase())).collect(Collectors.toList());
                for (String param : problematicParams) {
                    params.remove(param);
                }
            }
            String querystring = IOHelper.createQuerystring(params);
            return IOHelper.addQueryString(baseURL, querystring);
        } catch (Exception e) {
            throw new IllegalArgumentException("Invalid url: " + url);
        }
    }

    public static String sanitizeGFIContent(String gfiContent) {
        if (gfiContent == null) {
            return null;
        }
        final String[] tags = PropertyUtil.getCommaSeparatedList("gficontent.whitelist");
        HashMap<String, String[]> attributes = new HashMap<>();
        HashMap<String[], String[]> protocols = new HashMap<>();
        String[] allAttributes = PropertyUtil.getCommaSeparatedList("gficontent.whitelist.attr");
        if (allAttributes.length > 0) {
            attributes.put(":all", allAttributes);
        }
        List<String> attrProps = PropertyUtil.getPropertyNamesStartingWith("gficontent.whitelist.attr.");
        for (String attrProp : attrProps) {
            String[] parts = attrProp.split("\\.");
            if (parts[parts.length - 2].equals("protocol")) {
                protocols.put(new String[]{parts[parts.length - 3], parts[parts.length - 1]}, PropertyUtil.getCommaSeparatedList(attrProp));
            } else {
                attributes.put(parts[parts.length - 1], PropertyUtil.getCommaSeparatedList(attrProp));
            }
        }
        return HtmlHelper.cleanHTMLString(gfiContent, tags, attributes, protocols);
    }

    public static Set<String> getMandatoryFields(String type) {
        if (type == null || !MANDATORY_FIELDS.containsKey(type)) {
            return Collections.emptySet();
        }
        return MANDATORY_FIELDS.get(type);
    }

    public static Set<String> getRecognizedLayerTypes() {
        return MANDATORY_FIELDS.keySet();
    }

    public static void validateAndSanitizeLayerInput(MapLayer input) throws IllegalArgumentException {
        if (input == null) {
            throw new IllegalArgumentException("Layer data missing");
        }
        if (!hasValue(input.getType())) {
            throw new IllegalArgumentException("Required field missing 'type'");
        }
        Set<String> recognizedTypes = getRecognizedLayerTypes();
        if (!recognizedTypes.contains(input.getType())) {
            throw new IllegalArgumentException("Layer type is not recognized: " + input.getType() +
                    ". Recognized types are: " + LOG.getAsString(recognizedTypes));
        }

        Set<String> mandatoryFields = new HashSet<>(getMandatoryFields(input.getType()));
        boolean imported = isImportedMyFeatures(input);
        if (imported) {
            mandatoryFields.remove("url");
        }
        for (String field : mandatoryFields) {
            if (!hasValue(input, field)) {
                throw new IllegalArgumentException("Required field missing '" + field + "'");
            }
        }
        if (hasValue(input.getUrl())) {
            input.setUrl(LayerValidator.sanitizeUrl(input.getUrl()));
        }
        if (input.getVersion() == null) {
            input.setVersion("");
        }
        input.setLocale(LayerValidator.validateLocale(input.getLocale()));
        input.setGfi_content(LayerValidator.sanitizeGFIContent(input.getGfi_content()));
    }

    private static boolean isImportedMyFeatures(MapLayer input) {
        String name = input.getName();
        if (name != null && name.startsWith(IMPORTED_NAME_PREFIX)) {
            return true;
        }
        Map<String, Object> attributes = input.getAttributes();
        return attributes != null && attributes.get("myfeaturesId") != null;
    }

    private static boolean hasValue(MapLayer input, String field) {
        if (input == null || field == null) {
            return false;
        }
        String[] fieldPath = field.split("\\.");
        for (Method m : MapLayer.class.getDeclaredMethods()) {
            if (!m.getName().toLowerCase().equals("get" + fieldPath[0].toLowerCase())) {
                continue;
            }
            try {
                return hasValue(m.invoke(input), shiftArray(fieldPath));
            } catch (Exception e) {
                if (e instanceof IllegalArgumentException) {
                    throw (IllegalArgumentException) e;
                } else {
                    throw new ServiceRuntimeException("Unable to call getter for " + field, e);
                }
            }
        }
        return false;
    }

    protected static String[] shiftArray(String[] original) {
        if (original == null || original.length == 0) {
            return null;
        }
        return Arrays.copyOfRange(original, 1, original.length);
    }

    private static boolean hasValue(Object value, String... path) {
        if (value == null) {
            return false;
        }
        if (path.length == 0) {
            if (!(value instanceof String)) {
                throw new IllegalArgumentException("Required field is not string " + value);
            }
            return hasValue((String) value);
        }
        if (!(value instanceof Map)) {
            throw new IllegalArgumentException("There's required path to follow but didn't get a map: " + LOG.getAsString(value) +
                    ". Remaining path is: " + LOG.getAsString(path));
        }
        Object nextStep = ((Map<?, ?>) value).get(path[0]);
        return hasValue(nextStep, shiftArray(path));
    }

    private static boolean hasValue(String value) {
        return value != null && !value.trim().isEmpty();
    }
}
