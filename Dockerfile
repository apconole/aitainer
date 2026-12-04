ARG AITAINER_BASE=registry.fedoraproject.org/fedora:latest
FROM ${AITAINER_BASE}

ARG AITAINER_USER=aitainer

ENV LANG=C.UTF-8
ENV TERM=xterm-256color
ENV HOME=/home/${AITAINER_USER}

RUN dnf -y install emacs-nox \
        git git-lfs \
        gcc gcc-c++ clang llvm lld \
        make cmake ninja-build meson \
        autoconf automake libtool gettext \
        pkgconf-pkg-config \
        flex bison \
        elfutils-libelf-devel \
        openssl-devel \
        zlib-devel \
        libtirpc-devel \
        ncurses-devel \
        bc \
        perl perl-devel \
        python3 python3-pip python3-devel \
        python3-pytest python3-sphinx \
        rpm-build rpmdevtools \
        ccache \
        gdb lldb strace ltrace \
        valgrind \
        sparse \
        cscope ctags \
        diffutils patch \
        tar gzip xz unzip \
        curl wget rsync \
        iproute iputils net-tools \
        tcpdump ethtool \
        graphviz \
        jq \
        vim-enhanced neovim \
        tmux \
        openssh-clients \
        && dnf clean all

WORKDIR /home/${AITAINER_USER}

CMD ["/bin/bash"]
