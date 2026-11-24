#include <EXTERN.h>
#include <perl.h>
#include <XSUB.h>

EXTERN_C void boot_DynaLoader(pTHX_ CV *cv);

static void init_extensions(pTHX) {
    newXS("DynaLoader::boot_DynaLoader", boot_DynaLoader, __FILE__);
}

int main(int argc, char **argv, char **env) {
    PERL_SYS_INIT3(&argc, &argv, &env);
    PerlInterpreter *my_perl = perl_alloc();
    if (my_perl == NULL) {
        PERL_SYS_TERM();
        return 1;
    }

    perl_construct(my_perl);
    PL_exit_flags |= PERL_EXIT_DESTRUCT_END;

    int status = perl_parse(my_perl, init_extensions, argc, argv, NULL);
    if (status == 0) {
        status = perl_run(my_perl);
    }

    int cleanup_status = perl_destruct(my_perl);
    perl_free(my_perl);
    PERL_SYS_TERM();
    return status == 0 ? cleanup_status : status;
}
