#!/bin/bash -x

export PATH=~/.local/bin:$PATH

cd $WORKSPACE/lingvodoc/docker

# create status_file
status_file=~/tests_status.txt
rm -f $status_file
[ -d '/var/lib/docker' ] && echo Docker disc $(df -h /var/lib/docker | awk '{print $5}') > $status_file
echo -n "started at: " >> $status_file
echo `date` >> $status_file

# get backend commit hash
backend_commit=`git rev-parse HEAD`
echo $backend_commit > $WORKSPACE/backend_latest_commit.txt
echo -n "ligvodoc backend: " >> $status_file
echo $backend_commit >> $status_file

# static path
static_path=~/jenkins/static
mkdir -p $static_path

latest_dbdump=$(basename `find $static_path/lingvodoc-*.sql.xz | tail -1`)
echo $latest_dbdump > $WORKSPACE/latest_dbdump.txt

# copy and untar postgres dbdump if no ready image is found
if [ -n "$(docker images -q postgres:ready)" ] &&
   cmp -s $WORKSPACE/latest_dbdump.txt $static_path/latest_dbdump.txt; then

  export PG_IMG="postgres:ready"

else
(
  mkdir -p dbdump
  cd dbdump
  cp $static_path/zz-updatepasswords.sql .
  # to update database just copy the latest dump from ~/database_backups to ~/jenkins/static
  # and remove previous dump from ~/jenkins/static
  cp `find $static_path/lingvodoc-*.sql.xz | tail -1` .
  xz -fd lingvodoc-*.sql.xz
  cp $WORKSPACE/latest_dbdump.txt $static_path
)
fi

docker login -u $dockerhub_login -p $dockerhub_password

# early start postgres containers
docker-compose up -d pg

# wait for new frontend
cd $WORKSPACE/lingvodoc-react
commit=`git rev-parse HEAD`

if [[ "$commit" == `cat $static_path/frontend_latest_commit.txt` ]]; then
  echo "Latest frontend commit has not changed, skip waiting for a new build"
  latest_build=`curl -s -H 'Cache-Control: no-cache, no-store' -H 'Pragma: no-cache' -H "Authorization: token ${github_api_key}" https://api.github.com/repos/ispras/lingvodoc-react/releases | jq 'sort_by(.assets[0].id) | reverse | .[0]'`
  latest_build_url=`echo $latest_build | jq | grep "browser_download_url.*server.*staging" | cut -d '"' -f 4`
else
  wait_time=120 #minutes
  echo "New commit to frontend ($commit), waiting $wait_time minutes for a new successfull build"
  until [ $wait_time -eq 0 ]; do
    latest_build=`curl -s -H 'Cache-Control: no-cache, no-store' -H 'Pragma: no-cache' -H "Authorization: token ${github_api_key}" https://api.github.com/repos/ispras/lingvodoc-react/releases | jq 'sort_by(.assets[0].id) | reverse | .[0]'`
    latest_build_url=`echo $latest_build | jq | grep "browser_download_url.*server.*staging" | cut -d '"' -f 4`
    latest_build_name=`basename $latest_build_url`
    if [[ "$latest_build_name" == `cat $static_path/frontend_latest_build.txt` ]]; then
      let wait_time=wait_time-1
      echo "build not found yet, will run tests on previous build within $wait_time minutes"
      sleep 60
    else
      echo "new build $latest_build_name found, continue testing"
      commit=`echo $latest_build | jq | grep "target_commitish" | cut -d '"' -f 4`
      echo $commit > $static_path/frontend_latest_commit.txt
      break
    fi
  done
fi

# download and unpack frontend
cd $WORKSPACE/lingvodoc/docker
mkdir -p frontend/dist
cd frontend/dist
wget -q $latest_build_url
echo -n "ligvodoc frontend: " >> $status_file
echo `ls lingvodoc-react-server-*.tar.gz` >> $status_file
echo `ls lingvodoc-react-server-*.tar.gz` > $static_path/frontend_latest_build.txt
tar -xzf lingvodoc-react-server-*.tar.gz
rm -f lingvodoc-react-server-*

# get oslon lib latest commit
curl -s -H 'Cache-Control: no-cache, no-store' -H 'Pragma: no-cache' -H "Authorization: token ${github_api_key}" https://api.github.com/repos/ispras/lingvodoc-ext-oslon/commits | grep '"sha":' | head -n1 | awk -F '"' '{print $4}' > $WORKSPACE/oslon.txt

# rebuild backend in case of changes
cd $WORKSPACE/lingvodoc/docker
#if cmp -s $WORKSPACE/backend_latest_commit.txt $static_path/backend_latest_commit.txt &&
if cmp -s $WORKSPACE/lingvodoc/desktop-requirements.txt $static_path/desktop-requirements.txt &&
   cmp -s $WORKSPACE/lingvodoc/develop-requirements.txt $static_path/develop-requirements.txt &&
   cmp -s $WORKSPACE/lingvodoc/server-requirements-1.txt $static_path/server-requirements-1.txt &&
   cmp -s $WORKSPACE/lingvodoc/server-requirements-final.txt $static_path/server-requirements-final.txt &&
   cmp -s $static_path/uniparsers_check.txt $static_path/uniparsers_ref.txt &&
   cmp -s $WORKSPACE/oslon.txt $static_path/oslon.txt; then
   echo "no diff in requirements files, uniparsers or oslon lib version, skip docker build"
else
  cp $WORKSPACE/lingvodoc/*requirements*.txt $static_path
  cp $WORKSPACE/oslon.txt $static_path
  #cp $WORKSPACE/backend_latest_commit.txt $static_path
  cp $static_path/uniparsers_check.txt $static_path/uniparsers_ref.txt
  [ -n "$(docker images -q docker_api:latest)" ] && docker rmi -f docker_api:latest
  docker-compose build api
fi

sudo chown -R $usr:$grp $WORKSPACE

# run and renew containers
docker-compose up -d --no-recreate
docker exec docker_redis_1 redis-cli flushall
docker restart ngx

wait_time=2400 #seconds
while true
do
  echo "waiting $wait_time seconds for backend startup"
  sleep 5
  if [ `pgrep gunicorn | wc -l` -ne 0 ]; then
    echo "backend started, continue testing"
    break
  else
    let wait_time=wait_time-5
    if [ $wait_time -eq 0 ]; then
      echo "backend has not started, exiting..."
      sudo chown -R $usr:$grp $WORKSPACE
      exit 1
    fi
  fi
done

if [ -z "$(docker images -q postgres:ready)" ]; then
  try=1
  while docker ps | grep -wq postgres; do
    (( try == 1 )) && docker exec postgres su postgres -c "pg_ctl stop -m smart"
    (( try == 2 )) && docker exec postgres su postgres -c "pg_ctl stop"
    (( try == 3 )) && echo "FATAL: Can't stop postgres to create an image" && exit 1
    sleep 3 && (( try++ ))
  done
  docker commit postgres postgres:ready
  docker start postgres
  if !docker exec postgres su postgres -c "pg_isready -qt 300"; then
    echo "FATAL: Postgres is not running"
    exit 1
  fi
fi

cd $WORKSPACE/frontend
export LANG=en_US.utf8
export PORTAL_SERVER_URL=$host

echo "tests started at: `date`" >> $status_file
nosetests3 --nocapture --nologcapture --with-xunit --xunit-file=results_chrome.xml
echo "tests finished at: `date`" >> $status_file

sed -i 's/<testcase classname="/\0chrome./g' results_chrome.xml
echo -n "results for chrome: " >> $status_file
grep -o 'tests=[^>]*' results_chrome.xml >> $status_file
echo "Full report: http://jenkins.zeus.intra.ispras.ru/job/test_lingvodoc_frontend_copy/lastCompletedBuild/testReport" >> $status_file

echo "" >> $status_file
cat $static_path/uniparsers_ref.txt >> $status_file

cp $status_file $WORKSPACE

#clean old screenshots
find $WORKSPACE/frontend/Screenshots -name *.png -mtime +30 -type f -delete
