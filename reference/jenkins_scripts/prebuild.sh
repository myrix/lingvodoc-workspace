#!/bin/bash -x

### prebuild steps, cleanup ###

cd $WORKSPACE/lingvodoc/docker

# filling in docker.ini template
declare -A data=([workers_number]='8' \
                 [ld_development_access_key]='<REDACTED_staging_access_key>' \
                 [ld_development_secret_key]='<REDACTED_staging_secret_key>' \
                 [backend_prefix]="$host/" \
                 [temp_storage_prefix]='staging/')

cp docker.ini.template docker.ini

for key in ${!data[@]}; do
  sed -i "s|$key|${data[$key]}|" docker.ini
done

pkill chromedriver
pkill chrome

# stop and delete all containers except nginx and redis
waste_containers=$(echo -e "$(docker ps -aq)\n$(docker ps -aq --filter 'name=ngx|docker_redis_1')" | sort | uniq -u)
[ -z "$waste_containers" ] || docker rm $(docker stop $waste_containers)

# remove all unused volumes
docker volume prune -f

# delete waste images
waste_images=$(echo -e "$(docker images -q)\n$(docker images -q \
               --filter reference='postgres' \
               --filter reference='ubuntu' \
               --filter reference='redis:latest' \
               --filter reference='nginx:latest' \
               --filter reference='docker_api:latest' \
               --filter reference='docker_pg:latest' \
               )" | sort | uniq -u)
[ -z "$waste_images" ] || docker rmi -f $waste_images
