# Lua 5.1 (what the WoW client embeds) plus busted, for the specs in spec/.
# lua-zlib backs the C_EncodingUtil stub, so compressed payloads are checked against real zlib.
FROM alpine:3.20
RUN apk add --no-cache lua5.1 lua5.1-dev luarocks5.1 build-base zlib-dev git \
 && luarocks-5.1 install busted 2.2.0-1 \
 && luarocks-5.1 install lua-zlib 1.2-2
WORKDIR /addon
ENTRYPOINT ["busted", "--lua=lua5.1"]
