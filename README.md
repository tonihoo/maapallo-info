# Maapallo.info

Maapallo.info is a map based portal of global geospatial data related to human development, environment and other geographical phenomena.

![Maapallo.info screenshot](docs/maapallo-info-screenshot.png)

The portal is currently in its early development phase. You can access a live preview at https://maapallo.info using the following credentials:

Username: `earth`
Password: `isnotflat`

## Technical Implementation

The map portal runs on [Oskari](https://www.oskari.org/).

- **Oskari**: Java backend on Tomcat and the Oskari frontend (port 8080). The bundle lives in `oskari`, with the Maapallo layout in `custom/WEB-INF/jsp/geoportal.jsp`.
- **Database**: PostgreSQL + PostGIS. Inside Compose it is `db:5432`. On the host it is published at port 5433, because 5432 is the usual local Postgres port. Oskari keeps its configuration in `oskaridb`. The Postgres image also creates `db_dev` as its default database.
- **Layer files**: GeoJSON in the `data` folder. The map serves each file at `/data/<name>.geojson`.
- **PgAdmin**: Database administration interface (port 5050, local setup only)

Map layers, users, and views are managed with Oskari's own admin tools after signing in. The sample content creates an `admin` / `oskari` user on first start.

## Security & Environment Variables

This project uses environment variables for sensitive configuration:

- Copy `.env.example` to `.env` for local development
- Configure GitHub Secrets for production deployment
- Never commit `.env` files to version control

## Local Setup

### 1. Clone repository and navigate to folder

```bash
git clone https://github.com/tonihoo/maapallo-info.git
cd maapallo-info
```

### 2. Build and start application

```bash
# Build all Docker containers
docker compose build

# Start application in background
docker compose up -d

# Check that all containers are running
docker compose ps
```

Oskari creates its database tables on first startup. The first launch can take a couple of minutes.

### 3. Open application

- **Map**: [http://localhost:8080](http://localhost:8080)
- **Oskari admin login**: `admin` / `oskari` (created by the sample application content)
- **A layer file**: [http://localhost:8080/data/world.geojson](http://localhost:8080/data/world.geojson)
- **PgAdmin**: [http://localhost:5050](http://localhost:5050) (`oskaridb` is the Oskari database, `db_dev` is the default database created by the Postgres image)

## Development

### Starting the application

```bash
# Start all containers
docker compose up -d

# Or start individual containers
docker compose up -d oskari
docker compose up -d db
```

### Stopping containers

```bash
# Stop all containers
docker compose down

# Stop individual container
docker compose stop oskari
```

### Following logs

```bash
# Follow all container logs
docker compose logs -f

# Follow logs of one container
docker compose logs -f oskari
```

## Dependency Management

The running application is the Oskari image in `oskari`. Local Compose watches `oskari/custom/WEB-INF/jsp/geoportal.jsp` and Tomcat recompiles it on the next request, so layout changes do not need an image rebuild. Restart the Oskari container after changing server configuration. Rebuild the image after changing the frontend bundle, the favicon, or the Dockerfile:

```bash
docker compose build oskari
docker compose up -d oskari
```

The frontend source is `oskari/sample-application`. A production build writes `sample-application/dist/2.4.0`, which the Tomcat image copies in. Building that bundle needs the matching `oskari-frontend` checkout; the copy in this repository is already built.

## Container Rebuilding and Reset

### Rebuild containers

```bash
# Rebuild all containers (no cache)
docker compose build --no-cache

# Rebuild individual container
docker compose build --no-cache oskari
```

### Reset all containers and volumes

```bash
# Stop all containers and remove volumes
docker compose down -v

# Remove all containers, networks and build cache
docker compose down --rmi all --volumes --remove-orphans

# Build and start from scratch
docker compose build
docker compose up -d

```

Oskari applies its own database migrations the next time the `oskari` container starts.

### Database reset

```bash
# Stop database and remove data
docker compose stop db
docker compose rm db
docker volume rm $(docker volume ls -q | grep db)

# Start database again
docker compose up -d db

# Wait for the database to be ready, then start Oskari so it can migrate oskaridb
sleep 10
docker compose up -d oskari
```

## Testing

```bash
curl -fsS http://localhost:8080/healthz
curl -fsS -o /dev/null -w "%{http_code}\n" http://localhost:8080/
```

The map page and the files under `data/` are served by Oskari.

```bash
curl -fsS -o /dev/null -w "%{http_code}\n" http://localhost:8080/data/world.geojson
```

## Database

Oskari migrates `oskaridb` when the container starts (`db.additional.modules` in `oskari/oskari-server/lib/oskari-ext.properties`). Connection settings inside the container come from `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER`, and `DB_PASSWORD`.

Layer geometry lives in `data/` as one GeoJSON file per layer. Adding a file there and redeploying publishes it at `/data/<name>.geojson`. The Oskari layer list does not load these files on its own yet.

## Technical Documentation

### Oskari

**Technical stack:**

- **Oskari server**: Java application, `oskari-map.war`, running on Tomcat 10
- **Oskari frontend**: prebuilt bundle in `oskari/sample-application/dist/2.4.0`
- **Layout**: Maapallo header, side menu, basemap switcher, and 2D/3D toggle in `geoportal.jsp`
- **Redis**: started inside the Oskari container for Oskari's cache

The image publishes port 8080 through nginx. Tomcat listens on port 8081 inside the container. nginx serves `/data/` from the `data` folder and sends the rest of the site to Tomcat. Set `BASIC_AUTH_USERNAME` and `BASIC_AUTH_PASSWORD` to require HTTP basic auth in front of the map. Leave them empty for local use.

### PostgreSQL + PostGIS Database

**Configuration:**

- PostgreSQL 13 with PostGIS 3.3
- Spatial data support for geographic features
- Automatic spatial indexing for imported layers

## Troubleshooting

### Common issues

**Container won't start:**
```bash
# Check containers
docker compose ps

# View error logs
docker compose logs <container-name>

# Restart container
docker compose restart <container-name>
```

**Port already in use error:**
```bash
# Check what's using the port
lsof -i :8080  # Oskari
lsof -i :5433  # database

# Kill process or change port in docker-compose.yml
```

**Database connection error:**
```bash
# Check that database is running
docker compose ps db

# Test connection
docker compose exec db psql -U db_dev_user -d oskaridb -c "SELECT version();"
```

**Database contents:**
```bash
docker compose exec db psql -U db_dev_user -d oskaridb -c "\dt"
docker compose exec db psql -U db_dev_user -d db_dev -c "SELECT PostGIS_Version();"
```

**Map doesn't show changes:**
```bash
# Clear the browser cache or use a private window, then restart Oskari
docker compose restart oskari
```

## Azure Deployment

### Production URL ✅

- **Map**: https://maapallo.info/

The site is the Oskari container app `maapallo-client`. The deployment workflow builds `maapallo-oskari`, rolls that image onto `maapallo-client`, and removes the old GeoServer app. Oskari runs at 1.5 vCPU and 3 GiB. Postgres stays on `Standard_B1ms`. At North Europe list prices that is about $118 for Oskari, $13 for Postgres, and about $10 for storage, the registry, and logs, near $140 of the $160 monthly cap. The next database size, B2s, is about $53 and does not fit beside the larger Oskari app.

For detailed deployment instructions, see [AZURE_DEPLOYMENT_SETUP.md](./AZURE_DEPLOYMENT_SETUP.md).

### Viewing Azure Logs

```bash
# Stream live logs from Azure
az webapp log tail --name maapallo-info-app --resource-group maapallo-info-group

# Check container logs specifically
az webapp log tail --name maapallo-info-app --resource-group maapallo-info-group --provider application

# Check deployment logs
az webapp log deployment show --name maapallo-info-app --resource-group maapallo-info-group

# Check app status
az webapp show --name maapallo-info-app --resource-group maapallo-info-group --query state

# Restart the app
az webapp restart --name maapallo-info-app --resource-group maapallo-info-group
```
