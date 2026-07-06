FROM ubuntu:24.04

# Update and install packages
RUN apt-get -qqy update && \
    apt-get -qqy install \
      openconnect \
      ocproxy \
      privoxy

# Setup openconnect proxy entrypoint
ADD openconnect-proxy.sh /docker/openconnect-proxy.sh
ENTRYPOINT ["/docker/openconnect-proxy.sh"]

# Expose port 8123 for the http proxy
EXPOSE 8123
# Expose port 11080 for the socks proxy
EXPOSE 11080
