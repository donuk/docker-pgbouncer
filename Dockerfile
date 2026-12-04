FROM percona/percona-pgbouncer:1.26.1

# Add custom entrypoint script
COPY --chown=pgbouncer:pgbouncer entrypoint-wrapper.sh /entrypoint-wrapper.sh
RUN chmod +x /entrypoint-wrapper.sh

# Add the script that runs everything in /entrypoint.d/, then the command
COPY --chown=pgbouncer:pgbouncer run-entrypoint-d.sh /run-entrypoint-d.sh
RUN chmod +x /run-entrypoint-d.sh

# Add the configuration steps, run in name order
COPY --chown=pgbouncer:pgbouncer entrypoint.d/ /entrypoint.d/
RUN chmod +x /entrypoint.d/*.sh

ENTRYPOINT ["/entrypoint-wrapper.sh"]
CMD ["/usr/bin/pgbouncer", "/etc/pgbouncer/pgbouncer.ini"]
