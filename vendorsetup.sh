# Copyright (c) 2012-2015,2017 The Linux Foundation. All rights reserved.
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions are
# met:
#     * Redistributions of source code must retain the above copyright
#       notice, this list of conditions and the following disclaimer.
#     * Redistributions in binary form must reproduce the above
#       copyright notice, this list of conditions and the following
#       disclaimer in the documentation and/or other materials provided
#       with the distribution.
#     * Neither the name of The Linux Foundation nor the names of its
#       contributors may be used to endorse or promote products derived
#       from this software without specific prior written permission.
#
# THIS SOFTWARE IS PROVIDED "AS IS" AND ANY EXPRESS OR IMPLIED
# WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF
# MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NON-INFRINGEMENT
# ARE DISCLAIMED.  IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS
# BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
# CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
# SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR
# BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY,
# WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE
# OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN
# IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

#
# Environment variables influencing operation:
#    REPO - Path to repo executable (default: repo)

AUTO_HASHED_FILES="${AUTO_HASHED_FILES:-"vendor/qcom/opensource/automotive-patch/vendorsetup.sh"}"
REPO="${REPO:-repo}"

# Look for patch trees
AUTO_PATCH_DIRS=$(LANG=C sort -u <( \
  test -d device && find -L device -maxdepth 4 -type d -name patch ; \
  test -d vendor && find -L vendor -maxdepth 4 -type d -name patch \
) 2> /dev/null)

__tree_md5sum()
{
   (
      export LANG=C
      FILELIST="$(find $@ -type f ! -path "*/.*" 2>/dev/null | sort -fs) ${AUTO_HASHED_FILES}"
      if [[ -n "${AUTO_USE_REPO}" ]]; then
         ${REPO} manifest -r -o - 2>/dev/null
      fi
      cat ${FILELIST}
   ) | openssl dgst -md5
}


__abandon_branch()
{
  local branch=$1
  local FORCE="$2"


  if [[ -d .git ]]; then
     echo -ne "\033[2K"
     echo -n $(git remote -v | grep fetch | cut -f 2 | cut -d " " -f 1) $'\r'
     if [[ -n "$(git branch --list autogen_ephemeral_branch)" ]]; then
       if [[ "$FORCE" != "force" && $(whoami) != "lnxbuild" ]]; then
         if [[ -n $(git status --porcelain) ]]; then
            echo
            echo "ERROR: Uncommitted changes found in $branch/"
            echo "       You may force overwriting these changes"
            echo "       with |source build/envsetup.sh force|"
            echo
            return 1
         fi
       fi
       git reset --hard HEAD
       git clean -dfx
       ${REPO} abandon autogen_ephemeral_branch .
     fi
  else
     echo "NOTICE: Project $branch is not git managed, patches will not be automatically reverted"
  fi
}


__abandon_tree()
{
   local FORCE="$1"
   rm -f out/lastpatch.md5sum
   if [[ -d .repo ]]; then
     if [[ -f out/lastpatch.projects ]]; then
       echo 'Using project list from previous patch run'
       local projects=$(cat out/lastpatch.projects)
     else
       echo 'Calling | repo forall | This may take a while if repo sync has not been run recently...'
       local projects=$(repo forall -c pwd)
       echo 'Done.'
     fi

     for p in $projects; do
       cd $p ; __abandon_branch $p "$FORCE" ; cd $OLDPWD
     done
   fi
}


__patch_tree()
{
   (
      export GIT_COMMITTER_NAME=nobody
      export GIT_COMMITTER_EMAIL=nobody

      cd $(gettop)

      local TREE_ID=""
      if [[ -z "$AUTO_TREE_ID" ]]; then
         TREE_ID="all"
      else
         TREE_ID="$AUTO_TREE_ID all"
      fi

      echo "Tree IDs: ${TREE_ID}"
      echo "Patch directories: "
      for d in ${AUTO_PATCH_DIRS}; do
        echo "  $d"
      done

      if [[ -z "$AUTO_PATCH_DIRS" ]]; then
        exit
      fi

      set -e
      local LASTMD5SUM=invalid
      local MD5SUM=unknown
      if [[ -f out/lastpatch.md5sum ]]; then
         LASTMD5SUM=$(cat out/lastpatch.md5sum)
         MD5SUM=$(__tree_md5sum ${AUTO_PATCH_DIRS})
      fi
      if [[ -f out/lastpatch.treeid ]]; then
         LASTTREEID=$(cat out/lastpatch.treeid)
      fi
      FORCE=
      if [[ $1 == "force" ]]; then
        FORCE=force
        echo 'Force patching enabled'
      fi

      if [[ "force" == "$FORCE" ]]; then
          echo 'Force option enabled - Applying patches...'
      elif [[ "$LASTMD5SUM" != "$MD5SUM" ]]; then
          echo 'Changes in the patch tree(s) detected - Applying patches...'
      elif [[ "$LASTTREEID" != "$TREE_ID" ]]; then
          echo 'Tree IDs have changed - Applying patches...'
      else
          echo 'Environment already fully patched.'
      fi

      if [[ "$LASTMD5SUM" != "$MD5SUM" || "force" == "$FORCE" ||  "$LASTTREEID" != "$TREE_ID" ]]; then

         branch() {
            [[ -d $1 ]] || return 1

            echo $1 >> out/lastpatch.projects
            pushd $1 > /dev/null
            echo
            echo [entering $1]
            if [[ -d .git ]]; then
               if [[ -d .git/rebase-apply ]]; then
                 git am --abort
               fi

               __abandon_branch $1 "$FORCE"
               ${REPO} start autogen_ephemeral_branch .
            else
               echo "Notice: Project $1 is not managed by git."
            fi
         }
         am() {
            if [[ -d .git ]]; then
               git am $1
            else
               patch -p1 < $1
            fi
         }
         cherrypick() {
            cat $1 | cut -c 1-7 | xargs -n 1 git cherry-pick
         }
         git_rm() {
            if [[ -d .git ]]; then
               git rm -q $@
            else
               rm $@
            fi
         }
         git_add() {
            if [[ -d .git ]]; then
               git add $@
            fi
         }
         commit() {
            if [[ -d .git ]]; then
               git commit --all -m "$1" -q
            fi
         }

         # Find all of the patches and collate them into an associative array
         # indexed by project
         declare -a PRJ_LIST
         declare -a PATCH_LIST
         for DIR in ${AUTO_PATCH_DIRS} ; do
            for ID in ${TREE_ID} ; do
               local D=${DIR}/${ID}
               [[ -d $D ]] || continue
               PATCHES=$(find $D/ -type f | sort -fs)
               for P in ${PATCHES}; do
                  PRJ=$(dirname ${P#${DIR}/${ID}/})
                  PATCH_ADDED=0
                  for (( I=0 ; I<${#PRJ_LIST[@]} ; I++ )) ; do
                     if [[ ${PRJ_LIST[$I]} == ${PRJ} ]]; then
                        PATCH_ADDED=1
                        PATCH_LIST[$I]="${PATCH_LIST[$I]} $P"
                        break
                     fi
                  done
                  if [[ ${PATCH_ADDED} -eq 0 ]]; then
                     PRJ_LIST=("${PRJ_LIST[@]}" "${PRJ}")
                     PATCH_LIST=("${PATCH_LIST[@]}" "$P")
                  fi
               done
            done
         done


         # Only abandon if there are any patches that need to be applied.
         if [[ ${#PRJ_LIST[@]} -gt 0 ]] ; then
           echo "Patch list created. Projects to be patched:"
           for (( I=0 ; I<${#PRJ_LIST[@]} ; I++ )) ; do
              echo "    " ${PRJ_LIST[$I]}
           done
           __abandon_tree "$FORCE"
           rm -f out/lastpatch.projects
         elif [[ "$LASTTREEID" != "$TREE_ID" ]]; then
           # Also need to abandon old projects if TREE_ID has changed to prevent stale changes
           __abandon_tree "$FORCE"
           rm -f out/lastpatch.projects
         fi

         if [[ ${#PRJ_LIST[@]} -eq 0 ]] ; then
            echo "No patches found for tree ID '$TREE_ID'"
            mkdir -p out
            echo "" > out/lastpatch.projects
         fi

         # Run through each project and apply patches
         ROOT_DIR=${PWD}
         for (( I=0 ; I<${#PRJ_LIST[@]} ; I++ )) ; do
            local PRJ=${PRJ_LIST[$I]}
            local FAILED_PRJ=${PRJ}
            echo -n 'Patching '$PRJ $'\r'
            set +e
            (
               set -e
               if branch ${PRJ} ; then
                  if [[ -d .git ]]; then
                     if [[ "$FORCE" != "force" && $(whoami) != "lnxbuild" ]]; then
                        if [[ -n $(git status --porcelain) ]]; then
                           echo
                           echo "ERROR: Uncommitted changes found in ${PRJ}/"
                           echo "       You may force overwriting these changes"
                           echo "       with |source build/envsetup.sh force|"
                           echo
                           exit 1
                        fi
                     fi
                     # Ensure the project is clean before applying patches to it
                     git reset --hard HEAD
                     git clean -dfx
                  fi

                  declare -a PATCHNAME
                  for P in ${PATCH_LIST[$I]} ; do
                     # Skip patches that have already been applied by an earlier ID
                     local PATCH_APPLIED=0
                     for APPLIED in ${PATCHNAME} ; do
                        if [[ ${APPLIED} == $(basename $P) ]]; then
                           PATCH_APPLIED=1
                        fi
                     done
                     if [[ ${PATCH_APPLIED} -eq 1 ]]; then
                        continue
                     else
                        PATCHNAME="${PATCHNAME} $(basename $P)"
                     fi

                     echo "  ${P}"
                     case $P in
                     *.patch)  am ${ROOT_DIR}/$P ;;
                     *.sh)     source ${ROOT_DIR}/$P ; commit $P ;;
                     *.sha1)   cherrypick ${ROOT_DIR}/$P ;;
                     *)        echo ERROR: Unrecognized patch format ; exit 1 ;;
                     esac
                  done
                  popd > /dev/null
               fi
            )
            local ERR=$?
            if [[ ${ERR} -ne 0 ]]; then
               echo
               echo ERROR: Patching of ${FAILED_PRJ}/ failed.
               echo
               exit ${ERR}
            fi
            set -e
            echo -n 'Patching '$PRJ' Done'
         done

         mkdir -p out
         echo $(__tree_md5sum ${AUTO_PATCH_DIRS}) > out/lastpatch.md5sum
         echo $TREE_ID > out/lastpatch.treeid
      fi
   )
   ERR=$?

   if [[ ${ERR} -ne 0 ]]; then
      echo ERROR: PATCHES FAILED TO APPLY
      lunch() { echo ERROR: PATCHES FAILED TO APPLY;  return 1; }
      choosecombo() { lunch; }
   fi
   return ${ERR}
}

if [[ -z $1 ]]; then
   __patch_tree
else
   case $1 in
   clean) __abandon_tree force ;;
   force) __patch_tree force ;;
   np) echo "Skipping patch tree step...";;
   *) [[ -z "$PS1" ]] && __patch_tree || echo Error: Unknown command: $1
   esac
fi
