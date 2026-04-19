#! /bin/sh
### BEGIN INIT INFO
# Provides:		keto
# Required-Start:	$syslog $remote_fs postgresql
# Required-Stop:	$syslog $remote_fs postgresql
# Default-Start:	2 3 4 5
# Default-Stop:		0 1 6
# Short-Description:	Ory Keto - Zanzibar permissions service
# Description:		Ory Keto - Zanzibar-style relation tuples / permissions service
### END INIT INFO

PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
DAEMON=/usr/local/bin/keto
DAEMON_ARGS="serve -c /etc/keto/keto.yml"
NAME=keto
DESC="Ory Keto"

PIDFILE=/var/run/keto.pid
LOGFILE=/var/log/keto.log

test -x $DAEMON || exit 0

. /lib/lsb/init-functions

set -e

if [ "$(id -u)" != "0" ]; then
	log_failure_msg "Must be run as root."
	exit 1
fi

case "$1" in
  start)
	echo -n "Starting $DESC: "
	if start-stop-daemon --start --quiet --oknodo --background \
			--make-pidfile --pidfile $PIDFILE \
			--no-close \
			--exec $DAEMON -- $DAEMON_ARGS >> $LOGFILE 2>&1
	then
		echo "$NAME."
	else
		echo "failed"
	fi
	;;
  stop)
	echo -n "Stopping $DESC: "
	if start-stop-daemon --stop --retry forever/TERM/1 --quiet --oknodo \
			--pidfile $PIDFILE --exec $DAEMON
	then
		echo "$NAME."
	else
		echo "failed"
	fi
	rm -f $PIDFILE
	;;

  restart|force-reload)
	${0} stop
	${0} start
	;;

  status)
	status_of_proc -p ${PIDFILE} ${DAEMON} ${NAME}
	;;

  *)
	echo "Usage: /etc/init.d/$NAME {start|stop|restart|force-reload|status}" >&2
	exit 1
	;;
esac

exit 0
