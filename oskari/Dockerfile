FROM tomcat:10.1.60-jdk17-temurin

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        curl \
        nginx \
        openssl \
        postgresql-client \
        python3 \
        redis-server \
    && rm -rf /var/lib/apt/lists/* \
    && rm -rf /usr/local/tomcat/webapps/* \
    && rm -f /etc/nginx/sites-enabled/default

# Static frontend is served at /Oskari. The context file resolves
# ../../sample-application from Tomcat's webapps directory.
COPY oskari/sample-application /usr/local/sample-application

COPY oskari/oskari-server/lib/oskari-ext.properties /usr/local/tomcat/lib/oskari-ext.properties
COPY oskari/oskari-server/lib/log4j2.xml /usr/local/tomcat/lib/log4j2.xml
COPY oskari/oskari-server/lib/articlesByTag /usr/local/tomcat/lib/articlesByTag
COPY oskari/oskari-server/lib/img /usr/local/tomcat/lib/img
COPY oskari/oskari-server/conf/server.xml /usr/local/tomcat/conf/server.xml
COPY oskari/oskari-server/conf/Catalina/localhost/Oskari.xml /usr/local/tomcat/conf/Catalina/localhost/Oskari.xml

RUN sed -i 's/scheme="https" secure="true"/scheme="http" secure="false"/' /usr/local/tomcat/conf/server.xml

# The war is 103 MB, over GitHub's 100 MB limit, so the image downloads the
# official 3.4.0 package instead of keeping the file in git.
RUN curl -fsSL -o /tmp/oskari-3.4.0.zip https://download.osgeo.org/oskari/oskari-3.4.0.zip \
    && mkdir -p /tmp/oskari-pkg /usr/local/tomcat/webapps/ROOT \
    && cd /tmp/oskari-pkg \
    && jar xf /tmp/oskari-3.4.0.zip oskari-map.war \
    && cd /usr/local/tomcat/webapps/ROOT \
    && jar xf /tmp/oskari-pkg/oskari-map.war \
    && rm -rf /tmp/oskari-3.4.0.zip /tmp/oskari-pkg

# Imported admin layers are stored as wfslayer rows without a remote WFS address.
# Stock validation refuses to save them, which blocks style changes.
COPY oskari/src/org/oskari/maplayer/admin/LayerValidator.java /tmp/LayerValidator.java
RUN javac --release 17 \
        -cp "/usr/local/tomcat/webapps/ROOT/WEB-INF/lib/*" \
        -d /tmp/layer-validator \
        /tmp/LayerValidator.java \
    && jar uf /usr/local/tomcat/webapps/ROOT/WEB-INF/lib/service-map-3.4.0.jar \
        -C /tmp/layer-validator org/oskari/maplayer/admin/LayerValidator.class \
    && rm -rf /tmp/layer-validator /tmp/LayerValidator.java

# Sample layers shipped with Oskari have an English name only. The default
# language here is Finnish, and the first-run migration refuses a layer
# without one, which leaves the site as a Tomcat 404.
COPY oskari/patch-sample-locales.py /tmp/patch-sample-locales.py
RUN python3 /tmp/patch-sample-locales.py \
    && rm /tmp/patch-sample-locales.py

COPY oskari/custom/WEB-INF/jsp/geoportal.jsp /usr/local/tomcat/webapps/ROOT/WEB-INF/jsp/geoportal.jsp
COPY oskari/custom/favicon.ico /tmp/favicon.ico
RUN mkdir -p /tmp/fav/images \
    && cp /tmp/favicon.ico /tmp/fav/images/favicon.ico \
    && cp /tmp/favicon.ico /tmp/fav/images/favicon-light.ico \
    && cp /tmp/favicon.ico /tmp/fav/images/favicon-dark.ico \
    && cd /tmp/fav \
    && jar uf /usr/local/tomcat/webapps/ROOT/WEB-INF/lib/servlet-map-3.4.0.jar \
        images/favicon.ico images/favicon-light.ico images/favicon-dark.ico \
    && rm -rf /tmp/fav /tmp/favicon.ico
COPY oskari/nginx.conf.template /opt/nginx.conf.template
COPY oskari/unsd-proxy.py /opt/unsd-proxy.py
COPY oskari/publish-admin-layers.sql /opt/publish-admin-layers.sql
COPY oskari/enable-printout.sql /opt/enable-printout.sql
COPY oskari/docker-entrypoint.sh /docker-entrypoint.sh
# Layer files are imported through the map, not shipped in git.
# The directory stays so nginx can serve /data/ when a file is mounted there.
RUN mkdir -p /var/www/data \
    && chmod +x /docker-entrypoint.sh \
    && nginx -V 2>&1 | grep -q with-http_gzip_static_module

EXPOSE 8080
ENTRYPOINT ["/docker-entrypoint.sh"]
