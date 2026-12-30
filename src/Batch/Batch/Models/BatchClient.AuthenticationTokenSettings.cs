// ----------------------------------------------------------------------------------
//
// Copyright Microsoft Corporation
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// http://www.apache.org/licenses/LICENSE-2.0
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
// ----------------------------------------------------------------------------------

using Microsoft.Azure.Batch;
using System.Collections.Generic;
using System.Linq;
using Protocol = Microsoft.Azure.Batch.Protocol;
using BatchRequests = Microsoft.Azure.Batch.Protocol.BatchRequests;

namespace Microsoft.Azure.Commands.Batch.Models
{
    public partial class BatchClient
    {
        // Track 1 can resend retired settings stored on objects read from the service. Clear the request, not the caller's object.
        private static IEnumerable<BatchClientBehavior> WithoutAuthenticationTokenSettings(IEnumerable<BatchClientBehavior> additionalBehaviors)
        {
            Protocol.RequestInterceptor interceptor = new Protocol.RequestInterceptor(baseRequest =>
            {
                switch (baseRequest)
                {
                    case BatchRequests.TaskAddCollectionBatchRequest addTasks when addTasks.Parameters != null:
                        foreach (Protocol.Models.TaskAddParameter task in addTasks.Parameters)
                        {
                            task.AuthenticationTokenSettings = null;
                        }
                        break;

                    case BatchRequests.JobAddBatchRequest addJob when addJob.Parameters?.JobManagerTask != null:
                        addJob.Parameters.JobManagerTask.AuthenticationTokenSettings = null;
                        break;

                    case BatchRequests.JobScheduleAddBatchRequest addJobSchedule
                        when addJobSchedule.Parameters?.JobSpecification?.JobManagerTask != null:
                        addJobSchedule.Parameters.JobSpecification.JobManagerTask.AuthenticationTokenSettings = null;
                        break;

                    case BatchRequests.JobScheduleUpdateBatchRequest updateJobSchedule
                        when updateJobSchedule.Parameters?.JobSpecification?.JobManagerTask != null:
                        updateJobSchedule.Parameters.JobSpecification.JobManagerTask.AuthenticationTokenSettings = null;
                        break;
                }
            });

            return new List<BatchClientBehavior> { interceptor }.Concat(additionalBehaviors ?? Enumerable.Empty<BatchClientBehavior>());
        }
    }
}
